import Foundation

struct TranslationHistorySearch: Equatable, Sendable {
    let text: String
    let selection: TranslationHistory.Export
    let locale: Locale
    let entries: [UUID]

    init(_ query: String, selection: TranslationHistory.Export, locale: Locale, entries: [SavedTranslation]) {
        text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.selection = selection
        self.locale = locale
        self.entries = text.isEmpty ? [] : entries.map(\.id)
    }

    struct Hit: Sendable {
        enum Field: Hashable, Sendable { case source, translation, dictionary, service }
        let field: Field
        let excerpt: String
        let range: NSRange
    }

    struct Result: Sendable {
        let request: TranslationHistorySearch
        let hits: [UUID: Hit]
        var ids: Set<UUID> { Set(hits.keys) }
    }

    func run(in values: [SavedTranslation]) async throws -> Result {
        try await Task.sleep(for: .milliseconds(135))
        let worker = Task.detached(priority: .userInitiated) { try find(in: values) }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }

    func find(in values: [SavedTranslation]) throws -> Result {
        try Task.checkCancellation()
        var hits = [UUID: Hit]()
        for entry in values {
            try Task.checkCancellation()
            guard selection == .history ? entry.savedOnlyAsFavorite != true : entry.favorite else { continue }
            hits[entry.id] = match(entry.source, .source)
                ?? match(entry.result, .translation)
                ?? entry.dictionary.flatMap { match($0.plainText, .dictionary) }
                ?? match(entry.provider, .service)
        }
        try Task.checkCancellation()
        return Result(request: self, hits: hits)
    }

    private func match(_ value: String, _ field: Hit.Field) -> Hit? {
        guard !Task.isCancelled,
              let range = value.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                      locale: locale) else { return nil }
        let start = value.index(range.lowerBound, offsetBy: -8, limitedBy: value.startIndex) ?? value.startIndex
        let end = value.index(range.lowerBound, offsetBy: 96, limitedBy: value.endIndex) ?? value.endIndex
        let context = value[start..<end].map { $0.isNewline ? Character(" ") : $0 }
        let excerpt = (start > value.startIndex ? "…" : "") + String(context) + (end < value.endIndex ? "…" : "")
        // NSTextView uses UTF-16 offsets. Keep the range in the original, unfolded document.
        let selection = (value as NSString).rangeOfComposedCharacterSequences(for: NSRange(range, in: value))
        return Hit(field: field, excerpt: excerpt, range: selection)
    }
}
