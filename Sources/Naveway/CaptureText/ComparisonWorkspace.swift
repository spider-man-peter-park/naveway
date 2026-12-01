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
    var loadExternalServices: () async throws -> [TranslationComparisonService] = { try await BobWorkflowServices.translationAdapters() }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var external: [TranslationComparisonService]?
    @ViewState private var source: TranslationLanguage?
    @ViewState private var target = TranslationLanguage.english
    @AppStorage("translation.compare.serviceOrder") private var savedOrder = Data()
    @ViewState private var serviceRevision = 0
    @ViewState private var appleResult = ComparisonAppleResult()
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

        let identities: [TranslationComparisonService.Identity]
    }

    private var serviceList: [TranslationComparisonService.Identity] {
        TranslationProvider.allCases.map(BuiltInComparisonServices.identity(for:)) + (external ?? []).map(\.identity)
    }

    private var preferences: ComparisonPreferences {
        ComparisonPreferences(data: savedOrder, fallback: BuiltInComparisonServices.identity(for: .apple).id)
    }

    private var availableIDs: [String]? { external.map { _ in serviceList.map(\.id) } }

    private var selected: [String] { preferences.selected(available: serviceList.map(\.id)) }

    private var orderedList: [TranslationComparisonService.Identity] {
        let byID = Dictionary(uniqueKeysWithValues: serviceList.map { ($0.id, $0) })
        return selected.compactMap { byID[$0] } + serviceList.filter { !selected.contains($0.id) }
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
                    .disabled(external == nil || selected.isEmpty || source == target ||
                              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(active != nil)
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Services · \(selected.count) / \(TranslationComparisonSelection.limit)").font(.headline)
                    List(orderedList, id: \.id) { service in
                        HStack {
                            Toggle(service.title, isOn: selection(for: service.id))
                                .toggleStyle(.checkbox)
                                .disabled(selected.count >= TranslationComparisonSelection.limit && !selected.contains(service.id))
                            if selected.contains(service.id) {
                                Spacer()
                                Button("Move Up", systemImage: "chevron.up") { move(service.id, by: -1) }
                                    .labelStyle(.iconOnly).disabled(selected.first == service.id)
                                Button("Move Down", systemImage: "chevron.down") { move(service.id, by: 1) }
                                    .labelStyle(.iconOnly).disabled(selected.last == service.id)
                            }
                        }
                        .labelStyle(.automatic)
                        .buttonStyle(.borderless)
                        .disabled(external == nil || active != nil)
                    }
                    if external == nil {
                        ProgressView("Loading services…").controlSize(.small)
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
        .task(id: serviceRevision) {
            do {
                let loaded = try await loadExternalServices()
                guard !Task.isCancelled else { return }
                var known = Set(TranslationProvider.allCases.map { BuiltInComparisonServices.identity(for: $0).id })
                external = loaded.filter { !$0.identity.id.isEmpty && known.insert($0.identity.id).inserted }
            } catch {
                guard !Task.isCancelled else { return }
                external = []
                message = error.localizedDescription
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in
            invalidate()
            external = nil
            serviceRevision += 1
        }
        .translationTask(configuration) { [active] session in
            guard let comparison = active, comparison.builtIn.contains(.apple) else { return }
            let request = comparison.request
            do {
                let response = try await session.translate(request.text)
                let payload = TranslationComparisonPayload(text: response.targetText, detectedSourceLanguage: response.sourceLanguage.minimalIdentifier)
                appleResult.complete(request.id, with: .success(payload))
            } catch { appleResult.complete(request.id, with: .failure(error)) }
        }
        .onChange(of: text) { invalidate() }
        .onChange(of: source) { invalidate() }
        .onChange(of: target) { invalidate() }
        .onChange(of: selected) { invalidate() }
        .onDisappear { cancel() }
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { enabled in
            var updated = preferences
            updated.set(id, enabled: enabled, available: availableIDs)
            savedOrder = updated.data
        })
    }

    private func move(_ id: String, by distance: Int) {
        var updated = preferences
        updated.move(id, by: distance, available: availableIDs)
        savedOrder = updated.data
    }

    private func invalidate() {
        cancel()
        displayed = nil
        results = [:]
        message = nil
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
                        if service.id.hasPrefix("bob.") {
                            Text(String(service.id.dropFirst(4))).font(.caption).foregroundStyle(.secondary)
                        }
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
        case .streaming(let payload):
            HStack { ProgressView().controlSize(.small); Text("Translating…").foregroundStyle(.secondary) }
            TranslationResultText(text: payload.text, format: payload.format, dictionary: payload.dictionary)
        case .translated(let payload):
            if let code = payload.detectedSourceLanguage, result.request.sourceLanguage == nil {
                Text("Detected: \(languageName(code))").font(.caption).foregroundStyle(.secondary)
            }
            if let code = payload.reportedTargetLanguage, code != result.request.targetLanguage {
                Text("Returned target: " + languageName(code)).font(.caption).foregroundStyle(.secondary)
            }
            TranslationResultText(text: payload.text, format: payload.format, dictionary: payload.dictionary)
            HStack {
                Button("Copy Result") { copyToClipboard(payload.text) }
                TranslationCopyMenu(text: payload.text)
                SpeechActions(text: payload.text, language: payload.reportedTargetLanguage ?? result.request.targetLanguage, title: "Read Translation")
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
        guard let external else { return }
        let request = TranslationComparisonRequest(text: text, sourceLanguage: source?.rawValue, targetLanguage: target.rawValue)
        let comparison = Comparison(
            request: request,
            builtIn: TranslationProvider.allCases.filter { selected.contains(BuiltInComparisonServices.identity(for: $0).id) },
            external: external.filter { selected.contains($0.identity.id) },
            identities: orderedList.filter { selected.contains($0.id) }
        )
        results = [:]
        message = nil
        displayed = comparison
        active = comparison
        if comparison.builtIn.contains(.apple) {
            appleResult.prepare(request.id)
            let sourceLanguage = source.map { Locale.Language(identifier: $0.rawValue) }
            let targetLanguage = Locale.Language(identifier: target.rawValue)
            if configuration?.source == sourceLanguage, configuration?.target == targetLanguage {
                configuration?.invalidate()
            } else {
                configuration = TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
            }
        }
        let gate = appleResult
        operation = Task {
            await perform(comparison) { request in try await gate.value(for: request.id) }
        }
    }

    private func perform(_ comparison: Comparison, apple: BuiltInComparisonServices.Translate?) async {
        guard !Task.isCancelled, active?.request.id == comparison.request.id else { return }
        do {
            let adapters = comparison.builtIn.compactMap { BuiltInComparisonServices.adapter(for: $0, apple: apple) }
                + comparison.external
            let byID = Dictionary(uniqueKeysWithValues: adapters.map { ($0.identity.id, $0) })
            let selection = try TranslationComparisonSelection(comparison.identities.compactMap { byID[$0.id] })
            _ = await TranslationComparison.run(comparison.request, using: selection) { result in
                await MainActor.run {
                    guard active?.request.id == result.request.id, text == result.request.text,
                          source?.rawValue == result.request.sourceLanguage, target.rawValue == result.request.targetLanguage else { return }
                    results[result.id] = result
                }
            }
        } catch {
            if active?.request.id == comparison.request.id {
                message = error.localizedDescription
                for service in comparison.identities where results[service.id] == nil || results[service.id]?.isStreaming == true {
                    results[service.id] = .init(service: service, request: comparison.request,
                                                outcome: .failed(error.localizedDescription))
                }
            }
        }
        if active?.request.id == comparison.request.id {
            appleResult.cancel(comparison.request.id)
            active = nil
            operation = nil
        }
    }

    private func cancel() {
        guard let active else { return }
        for service in active.identities where results[service.id] == nil || results[service.id]?.isStreaming == true {
            results[service.id] = .init(service: service, request: active.request, outcome: .cancelled)
        }
        self.active = nil
        appleResult.cancel(active.request.id)
        operation?.cancel()
        operation = nil
        configuration = nil
    }
}
