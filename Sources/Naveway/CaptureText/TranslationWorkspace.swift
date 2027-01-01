import Foundation
import Security
import SwiftUI
import Translation

enum TranslationProviderError: LocalizedError {
    case credential(OSStatus)
    case missingKey
    case invalidKey
    case requestFailed(Int)
    case emptyResponse
    case unsupportedProvider
    case unsupportedLanguage(String)
    case unexpectedTranslationCount
    case textExceedsRequestLimit

    var errorDescription: String? { String(localized: localizedMessage) }

    var localizedMessage: LocalizedStringResource {
        switch self {
        case .credential(let status): "Could not access the translation key in Keychain (\(String(status)))."
        case .missingKey: "Save a DeepL API key before translating with this service."
        case .invalidKey: "The DeepL API key contains spaces, line breaks or control characters. Paste a single key."
        case .requestFailed(let code): "DeepL returned HTTP \(String(code)). Check your key and plan."
        case .emptyResponse: "The service returned no translated text."
        case .unsupportedProvider: "This provider does not use the DeepL API."
        case .unsupportedLanguage(let code): "This service does not support \(code)."
        case .unexpectedTranslationCount: "DeepL returned an unexpected number of translations."
        case .textExceedsRequestLimit: "A recognized text block exceeds the DeepL request size limit."
        }
    }
}

struct DeepLKeyDraft {
    private var plan: TranslationProvider?
    private var value = ""

    var hasChanges: Bool { !value.isEmpty }

    mutating func edit(_ input: String, for provider: TranslationProvider) {
        guard provider != .apple, !input.isEmpty else { self = Self(); return }
        plan = provider
        value = input
    }

    func text(for provider: TranslationProvider) -> String {
        plan == provider ? value : ""
    }

    mutating func select(_ provider: TranslationProvider, externalID: String?) {
        if externalID != nil || plan != provider { self = Self() }
    }

    static func normalized(_ value: String, for provider: TranslationProvider) throws -> String {
        guard provider != .apple else { throw TranslationProviderError.unsupportedProvider }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TranslationProviderError.missingKey }
        guard key.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw TranslationProviderError.invalidKey
        }
        return key
    }

    mutating func save(for provider: TranslationProvider, write: (String, TranslationProvider) throws -> Void) throws {
        let key = try Self.normalized(text(for: provider), for: provider)
        try write(key, provider)
        self = Self()
    }
}

struct DeepLKeyEditor: View {
    let provider: TranslationProvider
    @Binding var draft: DeepLKeyDraft
    @Binding var model: DeepLModel
    @Binding var message: LocalizedStringResource?
    var write: (String, TranslationProvider) throws -> Void = TranslationKeychain.save

    var body: some View {
        let key = draft.text(for: provider)
        let valid = (try? DeepLKeyDraft.normalized(key, for: provider)) != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SecureField("\(provider.rawValue) API key", text: Binding(get: { draft.text(for: provider) }, set: {
                    draft.edit($0, for: provider)
                    message = nil
                }))
                .id(provider)
                Button("Save Key") {
                    do {
                        try draft.save(for: provider, write: write)
                        message = "Saved the \(provider.rawValue) key in Keychain."
                    } catch { message = LocalizedStringResource(translationError: error) }
                }
                .disabled(!valid)
                Button("Clear Field") {
                    draft = DeepLKeyDraft()
                    message = nil
                }
                .disabled(key.isEmpty)
            }
            if !key.isEmpty && !valid {
                TranslationMessageView(message: TranslationProviderError.invalidKey.localizedMessage)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !key.isEmpty {
                Text("Save the new \(provider.rawValue) key or clear the field before translating. Clearing the field keeps the saved key.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("DeepL receives the text when you press Translate.").foregroundStyle(.secondary)
            }
            Picker("DeepL Model", selection: $model) {
                ForEach(DeepLModel.allCases) { model in Text(LocalizedStringKey(model.title)).tag(model) }
            }
        }
    }
}

enum TranslationKeychain {
    private static func query(for provider: TranslationProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Naveway",
            kSecAttrAccount as String: provider.rawValue + " API"
        ]
    }

    static func save(_ key: String, for provider: TranslationProvider) throws {
        let key = try DeepLKeyDraft.normalized(key, for: provider)
        let query = query(for: provider)
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw TranslationProviderError.credential(status) }
    }

    static func read(for provider: TranslationProvider) throws -> String {
        guard provider != .apple else { throw TranslationProviderError.unsupportedProvider }
        guard let key = try readIfPresent(for: provider) else { throw TranslationProviderError.missingKey }
        return key
    }

    private static func readIfPresent(for provider: TranslationProvider) throws -> String? {
        var lookup = query(for: provider)
        lookup[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let key = String(data: data, encoding: .utf8) else { throw TranslationProviderError.credential(status) }
        return key
    }

    static func backupKeys() throws -> [String: String] {
        var keys: [String: String] = [:]
        for provider in [TranslationProvider.deepLFree, .deepLPro] {
            if let key = try readIfPresent(for: provider), !key.isEmpty { keys[provider.rawValue] = key }
        }
        return keys
    }

    static func restoreMissingKeys(_ keys: [String: String]) -> Int {
        var failures = 0
        for provider in [TranslationProvider.deepLFree, .deepLPro] {
            guard let value = keys[provider.rawValue] else { continue }
            guard let key = try? DeepLKeyDraft.normalized(value, for: provider) else { failures += 1; continue }
            var item = query(for: provider)
            item[kSecValueData as String] = Data(key.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(item as CFDictionary, nil)
            if status != errSecSuccess && status != errSecDuplicateItem { failures += 1 }
        }
        return failures
    }
}

enum DeepLModel: String, CaseIterable, Identifiable, Sendable {
    case serviceDefault = "default"
    case preferQuality = "prefer_quality_optimized"
    case quality = "quality_optimized"
    case latency = "latency_optimized"

    static let freeKey = "translation.deepL.freeModel"
    static let proKey = "translation.deepL.proModel"
    var id: Self { self }
    var requestValue: String? { self == .serviceDefault ? nil : rawValue }

    var title: String {
        switch self {
        case .serviceDefault: "Service Default"
        case .preferQuality: "Prefer Quality"
        case .quality: "Quality Optimized"
        case .latency: "Latency Optimized"
        }
    }

    static func selected(for provider: TranslationProvider, defaults: UserDefaults = .standard) -> Self {
        guard provider != .apple else { return .serviceDefault }
        let key = provider == .deepLFree ? freeKey : proKey
        return defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .serviceDefault
    }
}

struct DeepLRequest: Encodable {
    let text: [String]
    let target_lang: String
    let source_lang: String?
    let model_type: String?

    struct Response: Decodable {
        struct Result: Decodable {
            let text: String
            let detected_source_language: String?
        }
        let translations: [Result]
    }

    static func request(for context: TranslationContext, key: String, model: DeepLModel = .serviceDefault) throws -> URLRequest {
        try request(text: [context.text], for: context, key: key, model: model)
    }

    private static func request(text: [String], for context: TranslationContext, key: String, model: DeepLModel) throws -> URLRequest {
        let key = try DeepLKeyDraft.normalized(key, for: context.provider)
        guard let url = URL(string: "https://\(context.provider.host)/v2/translate") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("DeepL-Auth-Key " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Self(
            text: text, target_lang: context.target.deepLCode, source_lang: context.sourceLanguage?.deepLSourceCode,
            model_type: (context.deepLModel ?? model).requestValue
        ))
        return request
    }

    static func batchRequests(_ texts: [String], for context: TranslationContext, key: String,
                              model: DeepLModel) throws -> [(request: URLRequest, count: Int)] {
        var requests: [(request: URLRequest, count: Int)] = []
        func append(_ batch: ArraySlice<String>) throws {
            let request = try request(text: Array(batch), for: context, key: key, model: model)
            if let body = request.httpBody, body.count <= 128 * 1024 {
                requests.append((request, batch.count))
            } else {
                guard batch.count > 1 else { throw TranslationProviderError.textExceedsRequestLimit }
                let middle = batch.startIndex + batch.count / 2
                try append(batch[..<middle])
                try append(batch[middle...])
            }
        }
        for start in stride(from: 0, to: texts.count, by: 50) {
            try append(texts[start..<min(start + 50, texts.count)])
        }
        return requests
    }

    static func batchTexts(from data: Data, expectedCount: Int) throws -> [String] {
        let translations = try JSONDecoder().decode(Response.self, from: data).translations
        guard translations.count == expectedCount else { throw TranslationProviderError.unexpectedTranslationCount }
        return translations.map(\.text)
    }

    static func translateBatch(_ texts: [String], for context: TranslationContext) async throws -> [String] {
        guard context.provider != .apple else { throw TranslationProviderError.unsupportedProvider }
        try Task.checkCancellation()
        let key = try TranslationKeychain.read(for: context.provider)
        let batches = try batchRequests(texts, for: context, key: key, model: .selected(for: context.provider))
        var translations: [String] = []
        for batch in batches {
            try Task.checkCancellation()
            let data = try await response(to: batch.request)
            try Task.checkCancellation()
            translations.append(contentsOf: try batchTexts(from: data, expectedCount: batch.count))
        }
        return translations
    }

    static func translate(_ context: TranslationContext) async throws -> TranslationComparisonPayload {
        guard context.provider != .apple else { throw TranslationProviderError.unsupportedProvider }
        try Task.checkCancellation()
        let key = try TranslationKeychain.read(for: context.provider)
        let request = try request(for: context, key: key, model: .selected(for: context.provider))
        try Task.checkCancellation()
        let data = try await response(to: request)
        try Task.checkCancellation()
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let result = decoded.translations.first, !result.text.isEmpty else {
            throw TranslationProviderError.emptyResponse
        }
        return TranslationComparisonPayload(text: result.text, detectedSourceLanguage: result.detected_source_language)
    }

    private static func response(to request: URLRequest) async throws -> Data {
        let proxy = try TranslationServiceProxy.current()
        let session: URLSession
        if let proxy {
            let config = URLSessionConfiguration.ephemeral
            config.urlCredentialStorage = nil
            config.httpCookieStorage = nil
            config.urlCache = nil
            proxy.apply(to: config)
            session = URLSession(configuration: config)
        } else {
            session = .shared
        }
        defer { if proxy != nil { session.finishTasksAndInvalidate() } }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw TranslationProviderError.requestFailed(status) }
        return data
    }
}

@available(macOS 15.0, *)
struct TranslationWorkspace: View {
    @Binding var text: String
    @FocusState private var editing: Bool
    @AppStorage(QuickTranslationTextSize.key) private var textSize = QuickTranslationTextSize.standard
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ObservedObject private var library = TranslationHistoryStore.shared
    @AppStorage("translation.singleProvider") private var provider: TranslationProvider = .apple
    @AppStorage("bob.workflow.single") private var externalID: String?
    @AppStorage(DeepLModel.freeKey) private var deepLFreeModel = DeepLModel.serviceDefault
    @AppStorage(DeepLModel.proKey) private var deepLProModel = DeepLModel.serviceDefault
    @ViewState private var plugins: [TranslationComparisonService] = []
    @ViewState private var revision = 0
    @ViewState private var comparing = false
    @AppStorage("translation.workspaceTarget") private var targetID = TranslationLanguage.english.rawValue
    private var preferredLanguages = PreferredTranslationLanguages()
    @ViewState private var sourceLanguage: TranslationLanguage?
    @ViewState private var config: TranslationSession.Configuration?
    @ViewState private var activity = TranslationActivity()
    private var submitted: TranslationRequest? { activity.request }
    @ViewState private var presentation: TranslationPresentation?
    @ViewState private var keyDraft = DeepLKeyDraft()
    @ViewState private var message: LocalizedStringResource?
    @ViewState private var networkTask: Task<Void, Never>?
    @ViewState private var speechSource = SpeechPlayback.Source.translation(UUID())

    init(text: Binding<String>) {
        _text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Service", selection: Binding(get: { externalID ?? provider.rawValue }, set: { id in
                    if let native = TranslationProvider(rawValue: id) { provider = native; externalID = nil }
                    else { externalID = id }
                })) {
                    TranslationServicePickerItems(plugins: plugins)
                    if let externalID, !plugins.contains(where: { $0.identity.id == externalID }) {
                        Text("Unavailable").tag(externalID)
                    }
                }
                Picker("Source", selection: $sourceLanguage) {
                    Text("Automatic").tag(nil as TranslationLanguage?)
                    ForEach(TranslationLanguage.allCases) { Text($0.title(in: locale)).tag(Optional($0)) }
                }
                TranslationTargetPicker(selection: $targetID, resolved: context.target)
                Button("Translate", action: submit)
                    .disabled(context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || sourceLanguage == context.target || busy || keyDraft.hasChanges)
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            QuickTranslationInputField(text: $text, pointSize: CGFloat(QuickTranslationTextSize.normalized(textSize)),
                                       lines: 2...4, focused: $editing)
                .disabled(busy)
                .onAppear { if text.isEmpty { editing = true } }
            HStack {
                ReadOriginalButton(text: context.text, language: context.sourceLanguage, source: speechSource)
                Button("Compare Services…") { comparing = true }.disabled(busy || keyDraft.hasChanges)
                if busy {
                    Button("Cancel Translation") {
                        SpeechPlayback.shared.stop(speechSource)
                        networkTask?.cancel()
                        submittedTranslationEnded()
                    }
                }
            }
            if externalID == nil && provider != .apple {
                DeepLKeyEditor(provider: provider, draft: $keyDraft,
                               model: provider == .deepLFree ? $deepLFreeModel : $deepLProModel, message: $message)
                    .disabled(busy)
            }
            if let partial = activity.preview, let submitted, submitted.context == context {
                ScrollView {
                    TranslationResultText(text: partial.text, format: partial.format, dictionary: partial.dictionary,
                                          reasoning: partial.reasoning, reasoningServiceID: submitted.context.externalService?.id,
                                          markdownSource: partial.markdownSource)
                }
                    .frame(maxHeight: 135)
                    .accessibilityLabel("Translation in progress")
            } else if let displayed = presentation?.visible(for: context), !displayed.historical {
                TranslationReview(displayed: displayed, library: library).id(displayed.entry.id)
            }
            if let message { TranslationMessageView(message: message).foregroundStyle(.secondary) }
            TranslationLibraryView(library: library, presentation: $presentation, busy: busy)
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
                complete(.init(text: response.targetText, detectedSourceLanguage: response.sourceLanguage.minimalIdentifier), for: request)
            } catch {
                guard !Task.isCancelled else { return }
                fail(error, for: request)
            }
        }
        .navewaySheet(isPresented: $comparing) {
            let current = context
            ComparisonWorkspace(text: text, source: sourceLanguage, target: current.automaticallySelectedTarget ? nil : current.target)
        }
        .task(id: revision) {
            do {
                plugins = try await BobWorkflowServices.translationAdapters()
            } catch { message = LocalizedStringResource(translationError: error) }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in revision += 1 }
        .onChange(of: provider) { keyDraft.select(provider, externalID: externalID) }
        .onChange(of: externalID) { keyDraft.select(provider, externalID: externalID) }
        .onChange(of: context) {
            message = nil
            if let presentation, !presentation.historical { self.presentation = nil }
            if let submitted, submitted.context != context {
                networkTask?.cancel()
                submittedTranslationEnded()
            }
        }
        .onDisappear {
            keyDraft = DeepLKeyDraft()
            networkTask?.cancel()
            submittedTranslationEnded()
        }
    }

    private var context: TranslationContext {
        let model = provider == .deepLFree ? deepLFreeModel : deepLProModel
        let direction = preferredLanguages.pair.direction(text: text, source: sourceLanguage, targetID: targetID)
        return TranslationContext(text: text, provider: provider, sourceLanguage: direction.source, target: direction.target,
                                  externalService: plugins.first { $0.identity.id == externalID }?.identity,
                                  deepLModel: externalID == nil && provider != .apple ? model : nil,
                                  automaticallySelectedTarget: direction.automaticallySelectedTarget)
    }

    private var busy: Bool { submitted != nil }

    private func submit() {
        let request = TranslationRequest(context: context)
        message = nil
        presentation = nil
        activity.start(request)
        SpeechPlayback.shared.readOriginalAutomatically(request.context.text, in: speechSource,
                                                        language: request.context.sourceLanguage)
        if let externalID {
            guard let plugin = plugins.first(where: { $0.identity.id == externalID }) else {
                fail(BobPluginFailure("The selected plugin is unavailable."), for: request)
                return
            }
            networkTask = Task {
                do {
                    let reply = try await plugin.translate(request.context.serviceRequest) { update in
                        await MainActor.run {
                            activity.receive(update, for: request, in: context)
                        }
                    }
                    try Task.checkCancellation()
                    complete(reply, for: request)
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
                    complete(output, for: request)
                } catch {
                    guard !Task.isCancelled else { return }
                    fail(error, for: request)
                }
            }
        }
    }

    private func submittedTranslationEnded() {
        activity.cancel()
        networkTask = nil
    }

    private func fail(_ error: Error, for request: TranslationRequest) {
        guard activity.accepts(request, in: context) else { return }
        submittedTranslationEnded()
        message = LocalizedStringResource(translationError: error)
    }

    private func complete(_ payload: TranslationComparisonPayload, for request: TranslationRequest) {
        guard payload.hasTranslation else {
            fail(TranslationProviderError.emptyResponse, for: request)
            return
        }
        guard let entry = activity.finish(payload, for: request, in: context) else { return }
        presentation = .current(entry, request.context, reasoning: payload.reasoning)
        networkTask = nil
        library.record(entry)
    }
}
