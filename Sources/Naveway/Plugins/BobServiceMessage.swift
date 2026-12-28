import SwiftUI

// Keep worker errors stable for JavaScript adapters. Format them only when presenting the result.
struct BobServiceMessage {
    let resource: LocalizedStringResource
    private let argument: String?

    init(_ message: String) {
        if let match = message.wholeMatch(of: #/The provider returned HTTP ([0-9]{3})\./#) {
            self.init(match.1) { "The provider returned HTTP \($0)." }
        } else if let match = message.wholeMatch(of: #/Cloud Vision could not recognize the image \(([0-9]+)\)\./#) {
            self.init(match.1) { "Cloud Vision could not recognize the image (\($0))." }
        } else if let match = message.wholeMatch(of: #/Youdao translation error ([0-9]+)\./#) {
            self.init(match.1) { "Youdao translation error \($0)." }
        } else if let match = message.wholeMatch(of: #/Baidu translation error ([0-9]+)\./#) {
            self.init(match.1) { "Baidu translation error \($0)." }
        } else if let match = message.wholeMatch(of: #/The plugin requires Bob API ([a-z0-9.]+)\. This host targets 1\.21\.3\./#) {
            self.init(match.1) { "The plugin requires Bob API \($0). This host targets 1.21.3." }
        } else if let match = message.wholeMatch(of: #/Missing supportLanguages\(\) or ([a-zA-Z]+)\(\) in main\.js\./#) {
            self.init(match.1) { "Missing supportLanguages() or \($0)() in main.js." }
        } else if let match = message.wholeMatch(of: #/Unsupported script filename: (.+)/#) {
            self.init(match.1) { "Unsupported script filename: \($0)" }
        } else if let match = message.wholeMatch(of: #/Module unavailable: (.+)/#) {
            self.init(match.1) { "Module unavailable: \($0)" }
        } else if let match = message.wholeMatch(of: #/Keychain: (.+)/#) {
            self.init(match.1) { "Keychain: \($0)" }
        } else if message.contains(where: { "%*_[]`".contains($0) }) {
            // Keep third-party formatting characters out of format strings and Markdown.
            self.init(message[...]) { "\($0)" }
        } else {
            self.init(resource: LocalizedStringResource(String.LocalizationValue(stringLiteral: message)), argument: nil)
        }
    }

    private init(_ value: Substring, format: (String) -> LocalizedStringResource) {
        let text = String(value)
        self.init(resource: format(text), argument: text)
    }

    private init(resource: LocalizedStringResource, argument: String?) {
        self.resource = resource
        self.argument = argument
    }

    var label: LocalizedStringKey {
        let key = resource.key
        guard let argument, let token = key.range(of: "%@") else { return LocalizedStringKey(key) }
        var parts = LocalizedStringKey.StringInterpolation(literalCapacity: key.utf8.count, interpolationCount: 1)
        parts.appendLiteral(String(key[..<token.lowerBound]))
        parts.appendInterpolation(Text(verbatim: argument))
        parts.appendLiteral(String(key[token.upperBound...]))
        return LocalizedStringKey(stringInterpolation: parts)
    }

    @MainActor func localized(using preferences: NavewayPreferences) -> String {
        let template = preferences.text(resource.key)
        guard let argument else { return template }
        return template.replacingOccurrences(of: "%@", with: argument)
    }
}

struct TranslationMessageView: View {
    let message: LocalizedStringResource
    @Environment(\.locale) private var locale

    var body: some View {
        var localized = message
        localized.locale = locale
        return Text(verbatim: String(localized: localized))
    }
}
