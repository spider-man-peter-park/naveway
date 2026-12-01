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
    var dictionary: TranslationDictionary? = nil
    var favorite: Bool
}

struct TranslationHistory: Codable {
    enum Export {
        case history
        case favorites
    }

    private(set) var entries: [SavedTranslation] = []

    mutating func record(source: String, result: String, provider: String, language: String,
                         sourceLanguage: String? = nil, format: TranslationContentFormat = .plain, dictionary: TranslationDictionary? = nil, recentLimit: Int = 50) {
        let index = entries.firstIndex {
            $0.source == source && $0.result == result && $0.provider == provider
                && $0.language == language && $0.sourceLanguage == sourceLanguage && ($0.format ?? .plain) == format && $0.dictionary == dictionary
        }
        let entry = index.map { entries.remove(at: $0) }
            ?? SavedTranslation(id: UUID(), source: source, result: result, provider: provider,
                                language: language, sourceLanguage: sourceLanguage, format: format, dictionary: dictionary, favorite: false)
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
            let extra = entry.dictionary.flatMap { $0.plainText != entry.result ? "\n\n### Dictionary\n\n" + Self.quote($0.plainText) : nil } ?? ""
            return """
            ## \(entry.provider) · \(entry.sourceLanguage ?? "Auto") → \(entry.language)

            ### Source

            \(Self.quote(entry.source))

            ### Translation

            \(Self.quote(entry.result))\(extra)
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

struct TranslationLanguage: RawRepresentable, CaseIterable, Hashable, Identifiable, Sendable {
    let rawValue: String
    var id: String { rawValue }

    init?(rawValue value: String) {
        guard !value.isEmpty, value.utf8.count <= 32 else { return nil }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        let letters: (Substring) -> Bool = { part in
            part.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
        }
        guard let base = parts.first, (2...3).contains(base.count), letters(base),
              base.lowercased() != "und" else { return nil }
        var codes = [base.lowercased()]
        var suffixes = parts.dropFirst()
        if let script = suffixes.first, script.count == 4, letters(script) {
            codes.append(script.capitalized)
            suffixes = suffixes.dropFirst()
        }
        if let region = suffixes.first {
            let numericRegion = region.utf8.count == 3 && region.utf8.allSatisfy { (48...57).contains($0) }
            guard suffixes.count == 1, region.count == 2 && letters(region) || numericRegion else { return nil }
            codes.append(region.uppercased())
        }
        rawValue = codes.joined(separator: "-")
    }

    static let english = Self(rawValue: "en")!
    static let chinese = Self(rawValue: "zh-Hans")!
    static let french = Self(rawValue: "fr")!
    static let german = Self(rawValue: "de")!
    static let japanese = Self(rawValue: "ja")!
    static let korean = Self(rawValue: "ko")!
    static let spanish = Self(rawValue: "es")!

    static let allCases: [Self] = {
        let base = "en zh-Hans zh-Hant fr de ja ko es it pt pt-BR pt-PT en-GB en-US ru ar id vi nl pl th tr sv uk bg cs da el et fi he hi hu lt lv nb ro sk sl ms bn ca fa fil hr is kk km kn lo ml mr my pa sr sw ta te ur yue".split(separator: " ")
        return base.compactMap { Self(rawValue: String($0)) }
    }()

    var title: String { Locale.current.localizedString(forIdentifier: rawValue) ?? rawValue }

    var deepLCode: String {
        switch rawValue {
        case "en": return "EN-US"
        case "pt": return "PT-PT"
        default: return rawValue.uppercased()
        }
    }

    var deepLSourceCode: String { String(rawValue.split(separator: "-")[0]).uppercased() }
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
