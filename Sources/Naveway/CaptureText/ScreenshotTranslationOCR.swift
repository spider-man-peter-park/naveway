import Foundation

struct ScreenshotTranslationOCR: Sendable {
    static let serviceKey = "translation.screenshotOCRService"
    static let languageKey = "translation.screenshotOCRLanguage"

    let serviceID: String
    let language: TranslationLanguage?

    init(defaults: UserDefaults = .standard) {
        serviceID = defaults.string(forKey: Self.serviceKey) ?? ""
        language = defaults.string(forKey: Self.languageKey).flatMap(TranslationLanguage.init(rawValue:))
    }

    var usesVision: Bool { serviceID.isEmpty }

    static func languages(for serviceID: String) -> [TranslationLanguage] {
        serviceID.isEmpty ? ImageTextRecognition.availableLanguages : TranslationLanguage.allCases
    }

    func recognize(_ image: Data, store: BobPluginStore = .shared,
                   executable: URL? = Bundle.main.executableURL) async throws -> String {
        try Task.checkCancellation()
        let text: String
        if usesVision {
            text = try await ImageTextRecognition.recognize(image, mode: .textOnly, language: language)
        } else {
            text = try await BobWorkflowServices.recognize(image, with: serviceID, language: language,
                                                           store: store, executable: executable)
        }
        try Task.checkCancellation()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.empty
        }
        return text
    }

    enum Failure: LocalizedError {
        case empty

        var errorDescription: String? { "No text was recognized in the selected region." }
    }
}
