import Foundation

struct NavewayScriptRequest: Decodable {
    enum Path: String, Decodable { case translate, ocr }

    struct Body: Decodable {
        let action: String
        let text: String?
        let imageBase64: String?
        let isSilent: Bool?
        let sourceLanguage: String?
        let targetLanguage: String?
    }

    let path: Path
    let body: Body

    enum Failure: LocalizedError {
        case invalidRequest, unsupportedAction, missingText, invalidImage, noSelection, cancelled, missingPermission
        case languageUnavailable, missingTranslationKit, couldNotOpen

        var errorDescription: String? {
            switch self {
            case .invalidRequest: return "Provide a JSON request containing path and body.action (up to 24 MiB)."
            case .unsupportedAction: return "Naveway does not support this scripting action."
            case .missingText: return "Provide text (up to 16 KiB) to translate."
            case .invalidImage: return "Provide a Base64-encoded image of up to 16 MiB."
            case .noSelection: return "Select some text and allow Naveway to read the selection in Accessibility settings."
            case .cancelled: return "The selection was cancelled."
            case .missingPermission: return "Allow Screen Recording for Naveway in System Settings to recognize a screen region."
            case .languageUnavailable: return "Download the source and target languages in macOS Translation, or provide both language tags."
            case .missingTranslationKit: return "Silent, on-device translation needs macOS 26 or later."
            case .couldNotOpen: return "The translation workspace could not be opened."
            }
        }
    }

    static func parse(_ string: String) throws -> Self {
        guard string.utf8.count <= 24 * 1024 * 1024, let data = string.data(using: .utf8),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { throw Failure.invalidRequest }
        let known: Set<String>
        switch value.path {
        case .ocr: known = ["snipOCR", "ocrImage", "fileOCR"]
        case .translate: known = ["selectionTranslate", "silentSelectionTranslate", "silentInputBoxTranslate",
                                 "snipTranslate", "inputTranslate", "pasteboardTranslate", "translateText", "translateImage"]
        }
        guard known.contains(value.body.action) else { throw Failure.unsupportedAction }
        if value.body.action == "translateText" { _ = try validatedText(value.body.text) }
        return value
    }

    static func validatedText(_ text: String?) throws -> String {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 16_384 else { throw Failure.missingText }
        return text
    }

    func image() throws -> Data {
        guard let string = body.imageBase64, !string.isEmpty, string.utf8.count <= 22_369_624,
              let data = Data(base64Encoded: string), !data.isEmpty, data.count <= 16 * 1024 * 1024
        else { throw Failure.invalidImage }
        return data
    }

    static func workspaceURL(_ text: String?) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "naveway"
        parts.host = text == nil ? "input" : "translate"
        if let text { parts.queryItems = [URLQueryItem(name: "text", value: try validatedText(text))] }
        guard let url = parts.url, TranslationLink(url: url) != nil else { throw Failure.couldNotOpen }
        return url
    }
}
