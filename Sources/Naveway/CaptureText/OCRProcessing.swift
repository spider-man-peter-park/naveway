import SwiftUI

enum OCRProcessing: Equatable, Sendable {
    case vision(ImageTextRecognition.Mode, ImageTextRecognition.TextLayout)
    case service(String, BobOCRLayout.TextStyle)

    @MainActor func recognize(_ image: Data, language: TranslationLanguage? = nil) async throws -> ImageTextRecognition.Output {
        switch self {
        case let .vision(mode, layout):
            return try await ImageTextRecognition.recognizeOutput(image, mode: mode, layout: layout, language: language)
        case let .service(id, layout):
            let text = try await BobWorkflowServices.recognize(image, with: id, language: language, layout: layout)
            return .init(text: text)
        }
    }

    @MainActor func recognize(_ files: ImageTextRecognition.FileBatch,
                              language: TranslationLanguage? = nil) async throws -> ImageTextRecognition.Batch {
        switch self {
        case let .vision(mode, layout):
            return try await files.recognize(mode: mode, layout: layout, language: language)
        case let .service(id, layout):
            return try await BobWorkflowServices.recognizeFiles(files, with: id, language: language, layout: layout)
        }
    }
}

struct OCRProcessingPreferences: DynamicProperty {
    @AppStorage(QuickOCRConfiguration.modeKey) var mode: ImageTextRecognition.Mode = .textAndQR
    @AppStorage(QuickOCRConfiguration.paragraphKey) var paragraphs = false
    @AppStorage(QuickOCRConfiguration.providerParagraphsKey) var providerParagraphs = false
    @AppStorage(QuickOCRConfiguration.localServiceParagraphsKey) var localParagraphs = false

    func processing(for service: String) -> OCRProcessing {
        if service.isEmpty { return .vision(mode, paragraphs ? .paragraphs : .lines) }
        return .service(service, .init(provider: providerParagraphs, local: localParagraphs))
    }
}

extension QuickOCRConfiguration {
    func processing(for service: String) -> OCRProcessing {
        service.isEmpty ? .vision(mode, layout) : .service(service, serviceLayout)
    }
}
