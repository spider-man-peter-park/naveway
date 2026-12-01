import Foundation

enum TranslationContentFormat: String, Codable, Equatable, Sendable {
    case plain, markdown, lines
}

struct SavedTranslation: Codable, Identifiable, Equatable {
    let id: UUID
    let source: String
    let result: String
    let provider: String
    let language: String
    var sourceLanguage: String? = nil
    var format: TranslationContentFormat? = nil
    var favorite: Bool
}

struct TranslationHistory: Codable {
    enum Export {
        case history
        case favorites
    }

    private(set) var entries: [SavedTranslation] = []

    mutating func record(source: String, result: String, provider: String, language: String,
                         sourceLanguage: String? = nil, format: TranslationContentFormat = .plain, recentLimit: Int = 50) {
        let index = entries.firstIndex {
            $0.source == source && $0.result == result && $0.provider == provider
                && $0.language == language && $0.sourceLanguage == sourceLanguage && ($0.format ?? .plain) == format
        }
        let entry = index.map { entries.remove(at: $0) }
            ?? SavedTranslation(id: UUID(), source: source, result: result, provider: provider,
                                language: language, sourceLanguage: sourceLanguage, format: format, favorite: false)
        entries.insert(entry, at: 0)
        trimRecent(to: recentLimit)
    }

    mutating func toggleFavorite(_ id: UUID, recentLimit: Int = 50) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].favorite.toggle()
        trimRecent(to: recentLimit)
    }

    mutating func trimRecent(to limit: Int) {
        let retained = Set(entries.lazy.filter { !$0.favorite }.prefix(max(0, limit)).map(\.id))
        entries.removeAll { !$0.favorite && !retained.contains($0.id) }
    }

    func exportMarkdown(_ selection: Export) -> String {
        let heading = selection == .history ? "# Translation History" : "# Favorite Translations"
        let selected = selection == .history ? entries : entries.filter(\.favorite)
        let sections = selected.map { entry in
            """
            ## \(entry.provider) · \(entry.sourceLanguage ?? "Auto") → \(entry.language)

            ### Source

            \(Self.quote(entry.source))

            ### Translation

            \(Self.quote(entry.result))
            """
        }
        return ([heading] + sections).joined(separator: "\n\n") + "\n"
    }

    private static func quote(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { "> \($0)" }.joined(separator: "\n")
    }
}

enum TranslationProvider: String, CaseIterable, Identifiable {
    case apple = "Apple"
    case deepLFree = "DeepL Free"
    case deepLPro = "DeepL Pro"

    var id: Self { self }

    var host: String {
        self == .deepLFree ? "api-free.deepl.com" : "api.deepl.com"
    }
}

enum TranslationLanguage: String, CaseIterable, Identifiable {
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

    var deepLSourceCode: String {
        self == .chinese ? "ZH" : rawValue.uppercased()
    }
}

struct TranslationContext: Equatable {
    let text: String
    let provider: TranslationProvider
    let sourceLanguage: TranslationLanguage?
    let target: TranslationLanguage
    var externalService: TranslationComparisonService.Identity? = nil
}

struct TranslationRequest: Equatable {
    let id = UUID()
    let context: TranslationContext
}

enum TranslationPresentation: Equatable {
    case current(SavedTranslation, TranslationContext)
    case history(SavedTranslation)

    var entry: SavedTranslation {
        switch self {
        case .current(let entry, _), .history(let entry): entry
        }
    }

    var historical: Bool {
        if case .history = self { return true }
        return false
    }

    func visible(for context: TranslationContext) -> Self? {
        switch self {
        case .current(_, let original) where original != context: nil
        default: self
        }
    }
}
