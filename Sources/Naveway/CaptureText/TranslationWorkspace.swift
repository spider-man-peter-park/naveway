import Foundation
import Security
import SwiftUI
import Translation

struct SavedTranslation: Codable, Identifiable, Equatable {
    let id: UUID
    let source: String
    let result: String
    let provider: String
    let language: String
    var favorite: Bool
}

struct TranslationHistory: Codable {
    private(set) var entries: [SavedTranslation] = []

    mutating func record(source: String, result: String, provider: String, language: String) {
        let index = entries.firstIndex {
            $0.source == source && $0.result == result && $0.provider == provider && $0.language == language
        }
        let entry = index.map { entries.remove(at: $0) }
            ?? SavedTranslation(id: UUID(), source: source, result: result, provider: provider,
                                language: language, favorite: false)
        entries.insert(entry, at: 0)
        let recent = entries.filter { !$0.favorite }
        if recent.count > 50 {
            let retained = Set(recent.prefix(50).map(\.id))
            entries.removeAll { !$0.favorite && !retained.contains($0.id) }
        }
    }

    mutating func toggleFavorite(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].favorite.toggle()
    }
}

private enum TranslationProvider: String, CaseIterable, Identifiable {
    case apple = "Apple"
    case deepLFree = "DeepL Free"
    case deepLPro = "DeepL Pro"

    var id: Self { self }

    var host: String {
        self == .deepLFree ? "api-free.deepl.com" : "api.deepl.com"
    }
}

private enum TranslationLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case chinese = "zh-Hans"
    case french = "fr"
    case german = "de"
    case japanese = "ja"
    case korean = "ko"
    case spanish = "es"

    var id: Self { self }
    var title: String { Locale.current.localizedString(forIdentifier: rawValue) ?? rawValue }

    var deepLCode: String {
        self == .english ? "EN-US" : rawValue.uppercased()
    }
}

private enum TranslationProviderError: LocalizedError {
    case credential(OSStatus)
    case missingKey
    case requestFailed(Int)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .credential(let status): "Could not access the translation key in Keychain (\(status))."
        case .missingKey: "Save a DeepL API key before translating with this service."
        case .requestFailed(let code): "DeepL returned HTTP \(code). Check your key and plan."
        case .emptyResponse: "The service returned no translated text."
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

private struct DeepLRequest: Encodable {
    let text: [String]
    let target_lang: String

    struct Response: Decodable {
        struct Result: Decodable { let text: String }
        let translations: [Result]
    }

    static func translate(_ text: String, language: TranslationLanguage, provider: TranslationProvider) async throws -> String {
        guard let url = URL(string: "https://\(provider.host)/v2/translate") else { throw URLError(.badURL) }
        let key = try TranslationKeychain.read(for: provider)
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("DeepL-Auth-Key " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Self(text: [text], target_lang: language.deepLCode))
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw TranslationProviderError.requestFailed(status) }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let result = decoded.translations.first?.text, !result.isEmpty else {
            throw TranslationProviderError.emptyResponse
        }
        return result
    }
}

@available(macOS 15.0, *)
struct TranslationWorkspace: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("translation.saveHistory") private var saveHistory = false
    @AppStorage("translation.history") private var savedHistory = Data()
    @ViewState private var provider: TranslationProvider = .apple
    @ViewState private var language: TranslationLanguage = .english
    @ViewState private var config: TranslationSession.Configuration?
    @ViewState private var submitted: String?
    @ViewState private var result = ""
    @ViewState private var key = ""
    @ViewState private var message: String?
    @ViewState private var busy = false
    @ViewState private var favoritesOnly = false
    @ViewState private var networkTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Service", selection: $provider) {
                    ForEach(TranslationProvider.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Target", selection: $language) {
                    ForEach(TranslationLanguage.allCases) { Text($0.title).tag($0) }
                }
                Button("Translate", action: submit)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            if provider != .apple {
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
            if !result.isEmpty {
                ScrollView { Text(result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 135)
                HStack {
                    SpeechActions(text: result)
                    Button("Copy Result") { copyToClipboard(result) }
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Toggle("Save history on this Mac", isOn: $saveHistory)
                Toggle("Favorites only", isOn: $favoritesOnly)
            }
            .toggleStyle(.checkbox)
            let entries = history.entries.filter { !favoritesOnly || $0.favorite }
            if entries.isEmpty {
                ContentUnavailableView("No saved translations", systemImage: "clock")
            } else {
                List(entries) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.source).lineLimit(1)
                            Text(entry.result).lineLimit(2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(entry.favorite ? "Remove Favorite" : "Favorite",
                               systemImage: entry.favorite ? "star.fill" : "star") {
                            var updated = history
                            updated.toggleFavorite(entry.id)
                            store(updated)
                        }
                        .labelStyle(.iconOnly)
                        Button("Show Result") { result = entry.result }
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
        .translationTask(config) { session in
            guard let submitted else { return }
            do {
                let response = try await session.translate(submitted)
                guard !Task.isCancelled else { return }
                complete(response.targetText, source: submitted, via: .apple, target: language)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
                busy = false
            }
        }
        .onChange(of: provider) { key = ""; message = nil }
        .onDisappear { networkTask?.cancel() }
    }

    private var history: TranslationHistory {
        (try? JSONDecoder().decode(TranslationHistory.self, from: savedHistory)) ?? TranslationHistory()
    }

    private func store(_ updated: TranslationHistory) {
        if let data = try? JSONEncoder().encode(updated) { savedHistory = data }
    }

    private func submit() {
        let target = language
        let service = provider
        message = nil
        result = ""
        busy = true
        if service == .apple {
            submitted = text
            let targetLanguage = Locale.Language(identifier: target.rawValue)
            if config?.target == targetLanguage { config?.invalidate() }
            else { config = TranslationSession.Configuration(source: nil, target: targetLanguage) }
        } else {
            networkTask = Task {
                do {
                    let output = try await DeepLRequest.translate(text, language: target, provider: service)
                    guard !Task.isCancelled else { return }
                    complete(output, source: text, via: service, target: target)
                } catch {
                    guard !Task.isCancelled else { return }
                    message = error.localizedDescription
                    busy = false
                }
            }
        }
    }

    private func complete(_ output: String, source: String, via service: TranslationProvider, target: TranslationLanguage) {
        result = output
        submitted = nil
        busy = false
        if saveHistory {
            var updated = history
            updated.record(source: source, result: output, provider: service.rawValue, language: target.rawValue)
            store(updated)
        }
    }
}
