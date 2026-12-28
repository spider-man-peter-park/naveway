import Foundation

enum ImageTranslationTextService: Sendable {
    case deepL(TranslationProvider)
    case plugin(TranslationComparisonService)

    func translate(_ recognition: ImageTranslationRecognition, source: TranslationLanguage,
                   target: TranslationLanguage) async throws -> ImageTranslationResult {
        var seen = Set<String>()
        let texts = recognition.regions.map(\.source).filter { seen.insert($0).inserted }
        let translated: [String: String]
        switch self {
        case .deepL(let provider):
            let context = TranslationContext(text: "", provider: provider, sourceLanguage: source, target: target)
            let results = try await DeepLRequest.translateBatch(texts, for: context)
            translated = Dictionary(uniqueKeysWithValues: zip(texts, results))
        case .plugin(let service):
            translated = try await Self.translateRegions(texts, source: source, target: target, with: service)
        }
        try Task.checkCancellation()
        let responses = recognition.regions.compactMap { region in
            translated[region.source].map { (id: Optional(region.id), text: $0) }
        }
        return ImageTranslationResult(regions: recognition.regions, responses: responses)
    }

    private static func translateRegions(_ texts: [String], source: TranslationLanguage, target: TranslationLanguage,
                                         with service: TranslationComparisonService) async throws -> [String: String] {
        let maximumConcurrentRequests = 3
        return try await withThrowingTaskGroup(of: (String, String).self, returning: [String: String].self) { group in
            var translations: [String: String] = [:]
            for (index, text) in texts.enumerated() {
                if index >= maximumConcurrentRequests, let (original, result) = try await group.next() {
                    translations[original] = result
                }
                try Task.checkCancellation()
                group.addTask {
                    try Task.checkCancellation()
                    let request = TranslationComparisonRequest(text: text, sourceLanguage: source.rawValue,
                                                               targetLanguage: target.rawValue)
                    let payload = try await service.translate(request)
                    try Task.checkCancellation()
                    if payload.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return (text, payload.dictionary?.plainText ?? "")
                    }
                    let value = payload.format == .markdown ? String(TranslationMarkdownPreview.inline(payload.text).characters) : payload.text
                    return (text, value)
                }
            }
            for try await (original, result) in group { translations[original] = result }
            return translations
        }
    }
}
