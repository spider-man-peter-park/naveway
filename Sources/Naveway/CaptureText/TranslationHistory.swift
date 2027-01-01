import Combine
import Foundation

enum TranslationContentFormat: String, Codable, Equatable, Sendable {
    case plain, markdown, lines
}

struct SavedTranslation: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let source: String
    let result: String
    let provider: String
    let language: String
    var sourceLanguage: String? = nil
    var format: TranslationContentFormat? = nil
    var dictionary: TranslationDictionary? = nil
    var markdownSource: BobMarkdownSource? = nil
    var favorite: Bool
    // Older records belonged to history, even if they were also starred.
    var savedOnlyAsFavorite: Bool? = nil
}

struct TranslationHistory: Codable {
    enum Export: Equatable, Sendable {
        case history
        case favorites

        var title: String { self == .history ? "Translation History" : "Favorite Translations" }
    }

    static let key = "translation.history"
    static let enabledKey = "translation.saveHistory"
    static let capacityKey = "translation.recentHistoryLimit"
    static let capacities = [25, 50, 100, 250, 500]
    private(set) var entries: [SavedTranslation] = []

    mutating func record(source: String, result: String, provider: String, language: String,
                         sourceLanguage: String? = nil, format: TranslationContentFormat = .plain,
                         dictionary: TranslationDictionary? = nil, markdownSource: BobMarkdownSource? = nil, recentLimit: Int = 50) {
        // Keep one favorite across canonically equivalent spellings, but use
        // the latest bytes for the source, translation, dictionary and exports.
        func recent(keeping previous: SavedTranslation? = nil) -> SavedTranslation {
            SavedTranslation(id: previous?.id ?? UUID(), source: source, result: result, provider: provider,
                             language: language, sourceLanguage: sourceLanguage, format: format,
                             dictionary: dictionary, markdownSource: markdownSource ?? previous?.markdownSource,
                             favorite: previous?.favorite ?? false)
        }
        let proposed = recent()
        let entry = index(matching: proposed).map { recent(keeping: entries.remove(at: $0)) } ?? proposed
        entries.insert(entry, at: 0)
        trimRecent(to: recentLimit)
    }

    mutating func toggleFavorite(_ id: UUID, recentLimit: Int = 50) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if entries[index].savedOnlyAsFavorite == true {
            entries.remove(at: index)
            return
        }
        entries[index].favorite.toggle()
        trimRecent(to: recentLimit)
    }

    func isFavorite(_ entry: SavedTranslation) -> Bool {
        index(matching: entry).map { entries[$0].favorite } ?? false
    }

    mutating func toggleFavorite(_ entry: SavedTranslation, recentLimit: Int) {
        if let index = index(matching: entry) {
            toggleFavorite(entries[index].id, recentLimit: recentLimit)
        } else {
            var favorite = entry
            favorite.favorite = true
            favorite.savedOnlyAsFavorite = true
            entries.insert(favorite, at: 0)
        }
    }

    private func index(matching entry: SavedTranslation) -> Int? {
        entries.firstIndex {
            $0.source == entry.source && $0.result == entry.result && $0.provider == entry.provider
                && $0.language == entry.language && $0.sourceLanguage == entry.sourceLanguage
                && ($0.format ?? .plain) == (entry.format ?? .plain) && $0.dictionary == entry.dictionary
        }
    }

    mutating func trimRecent(to limit: Int) {
        let retained = Set(entries.lazy.filter { !$0.favorite }.prefix(max(0, limit)).map(\.id))
        entries.removeAll { !$0.favorite && !retained.contains($0.id) }
    }

    func entries(for selection: Export) -> [SavedTranslation] {
        entries.filter { selection == .favorites ? $0.favorite : $0.savedOnlyAsFavorite != true }
    }

    struct MarkdownExport: Sendable {
        let entries: [SavedTranslation]
        let title: String
        let source: String
        let result: String
        let dictionary: String
        let automatic: String

        func markdown() -> String {
            var output = ""
            forEachSection { output += $0 }
            return output
        }

        func forEachSection(_ write: (String) throws -> Void) rethrows {
            try write("# " + title + "\n")
            for entry in entries {
                var output = "\n## \(entry.provider) · \(entry.sourceLanguage ?? automatic) → \(entry.language)\n"
                append(entry.source, under: source, to: &output)
                append(entry.result, under: result, to: &output)
                if let definition = entry.dictionary?.plainText, definition != entry.result {
                    append(definition, under: dictionary, to: &output)
                }
                try write(output)
            }
        }

        private func append(_ text: String, under heading: String, to output: inout String) {
            output += "\n### " + heading + "\n\n> "
            // Swift treats CRLF as one Character. Keep intentional blank and trailing lines.
            var start = text.startIndex
            for index in text.indices where text[index].isNewline {
                output.append(contentsOf: text[start..<index])
                output += "\n> "
                start = text.index(after: index)
            }
            output.append(contentsOf: text[start...])
            output += "\n"
        }
    }

    func markdownExport(_ selection: Export, matching ids: Set<UUID>? = nil,
                        localized: (String) -> String = { $0 }) -> MarkdownExport {
        MarkdownExport(entries: entries(for: selection).filter { ids?.contains($0.id) ?? true },
                       title: localized(selection.title), source: localized("Source Text"),
                       result: localized("Translation"), dictionary: localized("Dictionary"),
                       automatic: localized("Auto"))
    }

    func exportMarkdown(_ selection: Export, matching ids: Set<UUID>? = nil,
                        localized: (String) -> String = { $0 }) -> String {
        markdownExport(selection, matching: ids, localized: localized).markdown()
    }
}

@MainActor
final class TranslationHistoryExporter: ObservableObject {
    static let shared = TranslationHistoryExporter()
    @Published private var writing: Task<Void, Never>?
    @Published private(set) var message: LocalizedStringResource?
    var isExporting: Bool { writing != nil }

    func clearMessage() { message = nil }

    func save(_ document: TranslationHistory.MarkdownExport, to url: URL) {
        guard !isExporting else { return }
        guard !document.entries.isEmpty else {
            message = "No matching translations"
            return
        }
        let destination: CaptureExport.Destination
        do { destination = try CaptureExport.Destination(url) }
        catch {
            message = LocalizedStringResource(translationError: error)
            return
        }
        clearMessage()
        writing = Task {
            defer { writing = nil }
            do {
                try await destination.writeCancellable { handle in
                    try document.forEachSection { section in
                        try Task.checkCancellation()
                        try autoreleasepool { try handle.write(contentsOf: Data(section.utf8)) }
                    }
                }
                message = "Saved \(url.lastPathComponent)."
            } catch is CancellationError {
                message = "Export cancelled."
            } catch {
                message = LocalizedStringResource(translationError: error)
            }
        }
    }

    func cancel() { writing?.cancel() }

    // AppKit restricts input while waiting for a termination reply. Keep a slow export cancellable.
    func readyToQuit() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(1)
        while isExporting {
            guard ContinuousClock.now < deadline else {
                message = "Finish or cancel the translation export before quitting."
                return false
            }
            do { try await Task.sleep(for: .milliseconds(25)) }
            catch { return false }
        }
        return true
    }

    func finishWriting() async {
        await writing?.value
    }
}

@MainActor
final class TranslationHistoryStore: ObservableObject {
    static let shared = TranslationHistoryStore()
    @Published private(set) var history: TranslationHistory?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        history = Self.read(defaults)
    }

    private static func read(_ defaults: UserDefaults) -> TranslationHistory? {
        guard let stored = defaults.object(forKey: TranslationHistory.key) else { return TranslationHistory() }
        guard let bytes = stored as? Data else { return nil }
        return try? JSONDecoder().decode(TranslationHistory.self, from: bytes)
    }

    func record(_ entry: SavedTranslation) {
        guard defaults.bool(forKey: TranslationHistory.enabledKey) else { return }
        update { history, capacity in
            history.record(source: entry.source, result: entry.result, provider: entry.provider, language: entry.language,
                           sourceLanguage: entry.sourceLanguage, format: entry.format ?? .plain, dictionary: entry.dictionary,
                           markdownSource: entry.markdownSource, recentLimit: capacity)
        }
    }

    func toggleFavorite(_ entry: SavedTranslation) {
        update { $0.toggleFavorite(entry, recentLimit: $1) }
    }

    func toggleFavorite(id: UUID) {
        update { $0.toggleFavorite(id, recentLimit: $1) }
    }

    func trimRecent() {
        update { $0.trimRecent(to: $1) }
    }

    private func update(_ change: (inout TranslationHistory, Int) -> Void) {
        guard var current = Self.read(defaults) else { history = nil; return }
        let capacity = defaults.integer(forKey: TranslationHistory.capacityKey)
        change(&current, TranslationHistory.capacities.contains(capacity) ? capacity : 50)
        guard let data = try? JSONEncoder().encode(current) else { return }
        defaults.set(data, forKey: TranslationHistory.key)
        history = current
    }
}

enum TranslationProvider: String, CaseIterable, Identifiable, Sendable {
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
        let base = "en zh-Hans zh-Hant zh-HK fr de ja ko es es-ES es-MX it pt pt-BR pt-PT en-GB en-US ru ar id vi nl pl th tr sv uk bg cs da el et fi he hi hu lt lv nb ro sk sl ms af bn bs ca fa fil hr is kk km kn lo ml mr my pa sa sr sr-Cyrl sr-Latn sw ta te ur yue".split(separator: " ")
        return base.compactMap { Self(rawValue: String($0)) }
    }()

    func title(in locale: Locale) -> String { locale.localizedString(forIdentifier: rawValue) ?? rawValue }

    var deepLCode: String {
        switch rawValue {
        case "en": return "EN-US"
        case "pt": return "PT-PT"
        default: return rawValue.uppercased()
        }
    }

    var deepLSourceCode: String { String(rawValue.split(separator: "-")[0]).uppercased() }
}

// Request matching, document updates and copy feedback must detect changes
// between canonically equivalent spellings. Keep normal String equality for
// searches and favorites.
@propertyWrapper
struct VerbatimTranslationText: Equatable, Sendable {
    let wrappedValue: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wrappedValue.utf8.elementsEqual(rhs.wrappedValue.utf8)
    }
}

struct TranslationContext: Equatable {
    @VerbatimTranslationText var text: String
    let provider: TranslationProvider
    let sourceLanguage: TranslationLanguage?
    let target: TranslationLanguage
    var externalService: TranslationComparisonService.Identity? = nil
    var deepLModel: DeepLModel? = nil
    var automaticallySelectedTarget = false

    var serviceRequest: TranslationComparisonRequest {
        TranslationComparisonRequest(text: text, sourceLanguage: sourceLanguage?.rawValue, targetLanguage: target.rawValue,
                                     automaticallySelectedTarget: automaticallySelectedTarget)
    }
}

struct TranslationRequest: Equatable {
    let id = UUID()
    let context: TranslationContext
}

enum TranslationPresentation: Equatable {
    case current(SavedTranslation, TranslationContext, reasoning: String? = nil)
    case history(SavedTranslation)

    var entry: SavedTranslation {
        switch self {
        case .current(let entry, _, _), .history(let entry): entry
        }
    }

    var reasoning: String? {
        if case .current(_, _, let reasoning) = self { return reasoning }
        return nil
    }

    var reasoningServiceID: String? {
        if case .current(_, let context, _) = self { return context.externalService?.id }
        return nil
    }

    var historical: Bool {
        if case .history = self { return true }
        return false
    }

    func visible(for context: TranslationContext) -> Self? {
        switch self {
        case .current(_, let original, _) where original != context: nil
        default: self
        }
    }
}
