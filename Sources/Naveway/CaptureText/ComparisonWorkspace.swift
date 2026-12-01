import SwiftUI
import Translation

enum BuiltInComparisonServices {
    typealias Translate = @Sendable (TranslationComparisonRequest) async throws -> TranslationComparisonPayload

    static func identity(for provider: TranslationProvider) -> TranslationComparisonService.Identity {
        .init(id: "naveway.built-in.\(provider.rawValue)", title: provider.rawValue)
    }

    static func adapter(for provider: TranslationProvider, apple: Translate?) -> TranslationComparisonService? {
        let identity = identity(for: provider)
        if provider == .apple {
            guard let apple else { return nil }
            return TranslationComparisonService(identity: identity, translate: apple)
        }
        return TranslationComparisonService(identity: identity) { request in
            guard let target = TranslationLanguage(rawValue: request.targetLanguage) else {
                throw UnsupportedLanguage(code: request.targetLanguage)
            }
            let source: TranslationLanguage?
            if let code = request.sourceLanguage {
                guard let selectedSource = TranslationLanguage(rawValue: code) else { throw UnsupportedLanguage(code: code) }
                source = selectedSource
            } else {
                source = nil
            }
            return try await DeepLRequest.translate(TranslationContext(text: request.text, provider: provider,
                                                                        sourceLanguage: source, target: target))
        }
    }

    private struct UnsupportedLanguage: LocalizedError {
        let code: String
        var errorDescription: String? { "This service does not support \(code)." }
    }
}

@available(macOS 15.0, *)
struct ComparisonWorkspace: View {
    let text: String
    var loadExternalServices: () async throws -> [TranslationComparisonService] = { [] }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var external: [TranslationComparisonService] = []
    @ViewState private var source: TranslationLanguage?
    @ViewState private var target = TranslationLanguage.english
    @ViewState private var selected: Set<String> = [BuiltInComparisonServices.identity(for: .apple).id]
    @ViewState private var configuration: TranslationSession.Configuration?
    @ViewState private var active: Comparison?
    @ViewState private var displayed: Comparison?
    @ViewState private var results: [String: TranslationComparisonResult] = [:]
    @ViewState private var operation: Task<Void, Never>?
    @ViewState private var message: String?

    private struct Comparison {
        let request: TranslationComparisonRequest
        let builtIn: [TranslationProvider]
        let external: [TranslationComparisonService]

        var identities: [TranslationComparisonService.Identity] {
            builtIn.map(BuiltInComparisonServices.identity(for:)) + external.map(\.identity)
        }
    }

    private var serviceList: [TranslationComparisonService.Identity] {
        TranslationProvider.allCases.map(BuiltInComparisonServices.identity(for:)) + external.map(\.identity)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Source", selection: $source) {
                    Text("Automatic").tag(nil as TranslationLanguage?)
                    ForEach(TranslationLanguage.allCases) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Target", selection: $target) {
                    ForEach(TranslationLanguage.allCases) { Text($0.title).tag($0) }
                }
                Button("Compare", action: compare)
                    .disabled(selected.isEmpty || source == target ||
                              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(active != nil)
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Services · \(selected.count) / \(TranslationComparisonSelection.limit)").font(.headline)
                    List(serviceList, id: \.id) { service in
                        Toggle(service.title, isOn: selection(for: service.id))
                            .toggleStyle(.checkbox)
                            .disabled(active != nil || selected.count >= TranslationComparisonSelection.limit
                                      && !selected.contains(service.id))
                    }
                }
                .frame(minWidth: 180, idealWidth: 210)
                if let displayed {
                    resultsView(displayed)
                        .frame(minWidth: 390, maxWidth: .infinity)
                } else {
                    ContentUnavailableView("Compare Translation Services", systemImage: "rectangle.split.2x1",
                        description: Text("Choose services for the same text and language direction. Selected remote services can receive the text when you compare."))
                        .frame(minWidth: 390, maxWidth: .infinity)
                }
            }
            HStack {
                if let message { Text(message).foregroundStyle(.secondary) }
                if active != nil { Button("Cancel Comparison", action: cancel) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 700, minHeight: 470)
        .task {
            do {
                let loaded = try await loadExternalServices()
                guard !Task.isCancelled else { return }
                var known = Set(TranslationProvider.allCases.map { BuiltInComparisonServices.identity(for: $0).id })
                external = loaded.filter { !$0.identity.id.isEmpty && known.insert($0.identity.id).inserted }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
        }
        .translationTask(configuration) { [active] session in
            guard let comparison = active, comparison.builtIn.contains(.apple) else { return }
            await perform(comparison) { request in
                let response = try await session.translate(request.text)
                return TranslationComparisonPayload(text: response.targetText,
                                                    detectedSourceLanguage: response.sourceLanguage.minimalIdentifier)
            }
        }
        .onDisappear { cancel() }
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { enabled in
            if enabled {
                guard selected.count < TranslationComparisonSelection.limit else { return }
                selected.insert(id)
            } else {
                selected.remove(id)
            }
        })
    }

    private func resultsView(_ comparison: Comparison) -> some View {
        let request = comparison.request
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(direction(for: request)).font(.headline)
                Text(request.text).lineLimit(3).textSelection(.enabled).foregroundStyle(.secondary)
                ForEach(comparison.identities, id: \.id) { service in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(service.title).font(.subheadline.weight(.semibold))
                        if let result = results[service.id] {
                            resultRow(result)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    private func resultRow(_ result: TranslationComparisonResult) -> some View {
        switch result.outcome {
        case .translated(let payload):
            if let code = payload.detectedSourceLanguage, result.request.sourceLanguage == nil {
                Text("Detected: \(languageName(code))").font(.caption).foregroundStyle(.secondary)
            }
            Text(payload.text).textSelection(.enabled)
            HStack {
                Button("Copy Result") { copyToClipboard(payload.text) }
                SpeechActions(text: payload.text, language: result.request.targetLanguage, title: "Read Translation")
            }
        case .failed(let error):
            Text(error).textSelection(.enabled).foregroundStyle(.secondary)
        case .cancelled:
            Text("Cancelled").foregroundStyle(.secondary)
        }
    }

    private func direction(for request: TranslationComparisonRequest) -> String {
        "\(request.sourceLanguage.map(languageName) ?? "Automatic") → \(languageName(request.targetLanguage))"
    }

    private func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private func compare() {
        let request = TranslationComparisonRequest(text: text, sourceLanguage: source?.rawValue, targetLanguage: target.rawValue)
        let comparison = Comparison(
            request: request,
            builtIn: TranslationProvider.allCases.filter { selected.contains(BuiltInComparisonServices.identity(for: $0).id) },
            external: external.filter { selected.contains($0.identity.id) }
        )
        results = [:]
        message = nil
        displayed = comparison
        active = comparison
        if comparison.builtIn.contains(.apple) {
            let sourceLanguage = source.map { Locale.Language(identifier: $0.rawValue) }
            let targetLanguage = Locale.Language(identifier: target.rawValue)
            if configuration?.source == sourceLanguage, configuration?.target == targetLanguage {
                configuration?.invalidate()
            } else {
                configuration = TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
            }
        } else {
            operation = Task { await perform(comparison, apple: nil) }
        }
    }

    private func perform(_ comparison: Comparison, apple: BuiltInComparisonServices.Translate?) async {
        guard !Task.isCancelled, active?.request.id == comparison.request.id else { return }
        do {
            let adapters = comparison.builtIn.compactMap { BuiltInComparisonServices.adapter(for: $0, apple: apple) }
                + comparison.external
            let selection = try TranslationComparisonSelection(adapters)
            _ = await TranslationComparison.run(comparison.request, using: selection) { result in
                await MainActor.run {
                    guard active?.request.id == result.request.id else { return }
                    results[result.id] = result
                }
            }
        } catch {
            if active?.request.id == comparison.request.id {
                message = error.localizedDescription
                for service in comparison.identities where results[service.id] == nil {
                    results[service.id] = .init(service: service, request: comparison.request,
                                                outcome: .failed(error.localizedDescription))
                }
            }
        }
        if active?.request.id == comparison.request.id {
            active = nil
            operation = nil
        }
    }

    private func cancel() {
        guard let active else { return }
        for service in active.identities where results[service.id] == nil {
            results[service.id] = .init(service: service, request: active.request, outcome: .cancelled)
        }
        self.active = nil
        operation?.cancel()
        operation = nil
        configuration = nil
    }
}
