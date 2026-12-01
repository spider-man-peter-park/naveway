import Foundation
import Security
import SwiftUI
import Translation
import UniformTypeIdentifiers

private enum TranslationProviderError: LocalizedError {
    case credential(OSStatus)
    case missingKey
    case requestFailed(Int)
    case emptyResponse
    case unsupportedProvider

    var errorDescription: String? {
        switch self {
        case .credential(let status): "Could not access the translation key in Keychain (\(status))."
        case .missingKey: "Save a DeepL API key before translating with this service."
        case .requestFailed(let code): "DeepL returned HTTP \(code). Check your key and plan."
        case .emptyResponse: "The service returned no translated text."
        case .unsupportedProvider: "This provider does not use the DeepL API."
        }
    }
}

private enum TranslationKeychain {
    private static func query(for provider: TranslationProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Naveway",
            kSecAttrAccount as String: provider.rawValue + " API"
        ]
    }

    static func save(_ key: String, for provider: TranslationProvider) throws {
        let query = query(for: provider)
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw TranslationProviderError.credential(status) }
    }

    static func read(for provider: TranslationProvider) throws -> String {
        var lookup = query(for: provider)
        lookup[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &value)
        if status == errSecItemNotFound { throw TranslationProviderError.missingKey }
        guard status == errSecSuccess, let data = value as? Data,
              let key = String(data: data, encoding: .utf8) else { throw TranslationProviderError.credential(status) }
        return key
    }
}

struct DeepLRequest: Encodable {
    let text: [String]
    let target_lang: String
    let source_lang: String?

    struct Response: Decodable {
        struct Result: Decodable {
            let text: String
            let detected_source_language: String?
        }
        let translations: [Result]
    }

    static func request(for context: TranslationContext, key: String) throws -> URLRequest {
        guard context.provider != .apple else { throw TranslationProviderError.unsupportedProvider }
        guard let url = URL(string: "https://\(context.provider.host)/v2/translate") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("DeepL-Auth-Key " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Self(
            text: [context.text], target_lang: context.target.deepLCode, source_lang: context.sourceLanguage?.deepLSourceCode
        ))
        return request
    }

    static func translate(_ context: TranslationContext) async throws -> TranslationComparisonPayload {
        guard context.provider != .apple else { throw TranslationProviderError.unsupportedProvider }
        let key = try TranslationKeychain.read(for: context.provider)
        let request = try request(for: context, key: key)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw TranslationProviderError.requestFailed(status) }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let result = decoded.translations.first, !result.text.isEmpty else {
            throw TranslationProviderError.emptyResponse
        }
        return TranslationComparisonPayload(text: result.text, detectedSourceLanguage: result.detected_source_language)
    }
}

@available(macOS 15.0, *)
struct TranslationWorkspace: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("translation.saveHistory") private var saveHistory = false
    @AppStorage("translation.history") private var savedHistory = Data()
    @AppStorage("translation.recentHistoryLimit") private var recentLimit = 50
    @AppStorage("translation.singleProvider") private var provider: TranslationProvider = .apple
    @AppStorage("bob.workflow.single") private var externalID: String?
    @ViewState private var plugins: [TranslationComparisonService] = []
    @ViewState private var revision = 0
    @ViewState private var comparing = false
    @ViewState private var language: TranslationLanguage = .english
    @ViewState private var sourceLanguage: TranslationLanguage?
    @ViewState private var config: TranslationSession.Configuration?
    @ViewState private var submitted: TranslationRequest?
    @ViewState private var partial: TranslationComparisonPayload?
    @ViewState private var presentation: TranslationPresentation?
    @ViewState private var key = ""
    @ViewState private var message: String?
    @ViewState private var favoritesOnly = false
    @ViewState private var networkTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Service", selection: Binding(get: { externalID ?? provider.rawValue }, set: { id in
                    if let native = TranslationProvider(rawValue: id) { provider = native; externalID = nil }
                    else { externalID = id }
                })) {
                    ForEach(TranslationProvider.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    ForEach(plugins, id: \.identity.id) { Text($0.identity.title).tag($0.identity.id) }
                }
                Picker("Source", selection: $sourceLanguage) {
                    Text("Automatic").tag(nil as TranslationLanguage?)
                    ForEach(TranslationLanguage.allCases) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Target", selection: $language) {
                    ForEach(TranslationLanguage.allCases) { Text($0.title).tag($0) }
                }
                Button("Translate", action: submit)
                    .disabled(context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || sourceLanguage == language || busy)
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            HStack {
                Button("Compare Services…") { comparing = true }.disabled(busy)
                if busy { Button("Cancel Translation") { networkTask?.cancel(); submittedTranslationEnded() } }
            }
            if externalID == nil && provider != .apple {
                HStack {
                    SecureField("DeepL API key", text: $key)
                    Button("Save Key") {
                        do {
                            try TranslationKeychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: provider)
                            key = ""
                            message = "Key saved in Keychain."
                        } catch { message = error.localizedDescription }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .disabled(busy)
                Text("DeepL receives the text when you press Translate.").foregroundStyle(.secondary)
            }
            if let partial, let submitted, submitted.context == context {
                ScrollView { TranslationResultText(text: partial.text, format: partial.format) }
                    .frame(maxHeight: 135)
                    .accessibilityLabel("Translation in progress")
            } else if let displayed = presentation?.visible(for: context) {
                resultView(displayed).id(displayed.entry.id)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Toggle("Save history on this Mac", isOn: $saveHistory)
                Toggle("Favorites only", isOn: $favoritesOnly)
                Spacer()
                Menu("Export…") {
                    Button("Export History as Markdown…") { export(.history) }.disabled(history.entries.isEmpty)
                    Button("Export Favorites as Markdown…") { export(.favorites) }
                        .disabled(!history.entries.contains(where: \.favorite))
                }
            }
            .toggleStyle(.checkbox)
            Picker("Recent history capacity", selection: $recentLimit) {
                ForEach([25, 50, 100, 250, 500], id: \.self) { limit in Text("\(limit)").tag(limit) }
            }
            .fixedSize()
            let entries = history.entries.filter { !favoritesOnly || $0.favorite }
            if entries.isEmpty {
                ContentUnavailableView("No saved translations", systemImage: "clock")
            } else {
                List(entries) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.source).lineLimit(1)
                            Text(entry.result).lineLimit(2).foregroundStyle(.secondary)
                            Text(provenance(entry)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(entry.favorite ? "Remove Favorite" : "Favorite",
                               systemImage: entry.favorite ? "star.fill" : "star") {
                            var updated = history
                            updated.toggleFavorite(entry.id, recentLimit: recentLimit)
                            store(updated)
                        }
                        .labelStyle(.iconOnly)
                        Button("Show Saved Result") { presentation = .history(entry) }
                            .disabled(busy)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 600, minHeight: 450)
        .translationTask(config) { [submitted] session in
            guard let request = submitted, request.context.externalService == nil, request.context.provider == .apple else { return }
            do {
                let response = try await session.translate(request.context.text)
                guard !Task.isCancelled else { return }
                complete(response.targetText, for: request, detectedSource: response.sourceLanguage.minimalIdentifier)
            } catch {
                guard !Task.isCancelled else { return }
                fail(error, for: request)
            }
        }
        .sheet(isPresented: $comparing) { ComparisonWorkspace(text: text) }
        .task(id: revision) {
            do {
                plugins = try await BobWorkflowServices.translationAdapters()
                if let externalID, !plugins.contains(where: { $0.identity.id == externalID }) { self.externalID = nil }
            } catch { message = error.localizedDescription }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in revision += 1 }
        .onChange(of: provider) { key = "" }
        .onChange(of: context) {
            message = nil
            if let presentation, !presentation.historical { self.presentation = nil }
            if let submitted, submitted.context != context {
                networkTask?.cancel()
                submittedTranslationEnded()
            }
        }
        .onChange(of: recentLimit) {
            var updated = history
            updated.trimRecent(to: recentLimit)
            store(updated)
        }
        .onDisappear { networkTask?.cancel(); submittedTranslationEnded() }
    }

    private var history: TranslationHistory {
        (try? JSONDecoder().decode(TranslationHistory.self, from: savedHistory)) ?? TranslationHistory()
    }

    private func store(_ updated: TranslationHistory) {
        if let data = try? JSONEncoder().encode(updated) { savedHistory = data }
    }

    private var context: TranslationContext {
        TranslationContext(text: text, provider: provider, sourceLanguage: sourceLanguage, target: language,
                           externalService: plugins.first { $0.identity.id == externalID }?.identity)
    }

    private var busy: Bool { submitted != nil }

    private func provenance(_ entry: SavedTranslation) -> String {
        let source = entry.sourceLanguage.flatMap { Locale.current.localizedString(forIdentifier: $0) }
            ?? entry.sourceLanguage ?? "Automatic"
        let target = Locale.current.localizedString(forIdentifier: entry.language) ?? entry.language
        return "\(entry.provider) · \(source) → \(target)"
    }

    private func resultView(_ displayed: TranslationPresentation) -> some View {
        let entry = displayed.entry
        return VStack(alignment: .leading, spacing: 8) {
            Text(displayed.historical ? "Saved Result · \(provenance(entry))" : provenance(entry))
                .font(.callout.weight(.medium))
            ScrollView {
                TranslationResultText(text: entry.result, format: entry.format ?? .plain)
            }
            .frame(maxHeight: 135)
            HStack {
                SpeechActions(text: entry.result, language: entry.language,
                              title: displayed.historical ? "Read Saved Result" : "Read Translation",
                              original: .init(text: entry.source, language: entry.sourceLanguage,
                                              title: displayed.historical ? "Read Saved Original" : "Read Original"))
                TranslationCopyMenu(text: entry.result)
                Button(displayed.historical ? "Copy Saved Result" : "Copy Result") {
                    copyToClipboard(entry.result)
                }
            }
        }
    }

    private func export(_ selection: TranslationHistory.Export) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = selection == .history ? "Translation History.md" : "Favorite Translations.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try history.exportMarkdown(selection).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            message = error.localizedDescription
        }
    }

    private func submit() {
        let request = TranslationRequest(context: context)
        message = nil
        presentation = nil
        partial = nil
        submitted = request
        if let externalID {
            guard let plugin = plugins.first(where: { $0.identity.id == externalID }) else {
                fail(BobPluginFailure("The selected plugin is unavailable."), for: request)
                return
            }
            networkTask = Task {
                do {
                    let reply = try await plugin.translate(.init(text: request.context.text,
                        sourceLanguage: request.context.sourceLanguage?.rawValue, targetLanguage: request.context.target.rawValue)) { update in
                        await MainActor.run {
                            guard submitted?.id == request.id, context == request.context else { return }
                            partial = update
                        }
                    }
                    try Task.checkCancellation()
                    complete(reply.text, for: request, detectedSource: reply.detectedSourceLanguage,
                             reportedTarget: reply.reportedTargetLanguage, format: reply.format)
                } catch { if !Task.isCancelled { fail(error, for: request) } }
            }
        } else if request.context.provider == .apple {
            let source = request.context.sourceLanguage.map { Locale.Language(identifier: $0.rawValue) }
            let target = Locale.Language(identifier: request.context.target.rawValue)
            if config?.source == source, config?.target == target {
                config?.invalidate()
            } else {
                config = TranslationSession.Configuration(source: source, target: target)
            }
        } else {
            networkTask = Task {
                do {
                    let output = try await DeepLRequest.translate(request.context)
                    guard !Task.isCancelled else { return }
                    complete(output.text, for: request, detectedSource: output.detectedSourceLanguage)
                } catch {
                    guard !Task.isCancelled else { return }
                    fail(error, for: request)
                }
            }
        }
    }

    private func submittedTranslationEnded() {
        partial = nil
        submitted = nil
        networkTask = nil
    }

    private func fail(_ error: Error, for request: TranslationRequest) {
        guard submitted?.id == request.id, context == request.context else { return }
        submittedTranslationEnded()
        message = error.localizedDescription
    }

    private func complete(_ output: String, for request: TranslationRequest, detectedSource: String? = nil,
                          reportedTarget: String? = nil, format: TranslationContentFormat = .plain) {
        guard submitted?.id == request.id, context == request.context else { return }
        let submittedContext = request.context
        let entry = SavedTranslation(id: UUID(), source: submittedContext.text, result: output,
                                     provider: submittedContext.externalService.map { $0.title + " [" + $0.id + "]" } ?? submittedContext.provider.rawValue,
                                     language: reportedTarget ?? submittedContext.target.rawValue,
                                     sourceLanguage: detectedSource ?? submittedContext.sourceLanguage?.rawValue, format: format, favorite: false)
        presentation = .current(entry, submittedContext)
        submittedTranslationEnded()
        if saveHistory {
            var updated = history
            updated.record(source: entry.source, result: entry.result, provider: entry.provider,
                           language: entry.language, sourceLanguage: entry.sourceLanguage, format: format, recentLimit: recentLimit)
            store(updated)
        }
    }
}
