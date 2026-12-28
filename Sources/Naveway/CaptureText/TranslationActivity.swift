import Foundation

/// Only the final result of the currently displayed request can enter translation history.
struct TranslationActivity {
    private(set) var request: TranslationRequest?
    private(set) var preview: TranslationComparisonPayload?

    mutating func start(_ request: TranslationRequest) {
        self.request = request
        preview = nil
    }

    mutating func cancel() {
        request = nil
        preview = nil
    }

    func accepts(_ submitted: TranslationRequest, in context: TranslationContext) -> Bool {
        request?.id == submitted.id && submitted.context == context
    }

    mutating func receive(_ update: TranslationComparisonPayload, for submitted: TranslationRequest, in context: TranslationContext) {
        guard accepts(submitted, in: context) else { return }
        preview = update
    }

    mutating func finish(_ output: TranslationComparisonPayload, for submitted: TranslationRequest, in context: TranslationContext) -> SavedTranslation? {
        guard accepts(submitted, in: context) else { return nil }
        cancel()
        return SavedTranslation(id: UUID(), source: context.text, result: output.text,
                                provider: context.externalService.map { $0.title + " [" + $0.id + "]" } ?? context.provider.rawValue,
                                language: output.reportedTargetLanguage ?? context.target.rawValue,
                                sourceLanguage: output.detectedSourceLanguage ?? context.sourceLanguage?.rawValue,
                                format: output.format, dictionary: output.dictionary,
                                markdownSource: output.markdownSource, favorite: false)
    }
}
