import NaturalLanguage
import SwiftUI

struct TranslationLanguagePair: Sendable {
    static let primaryKey = "translation.primaryLanguage"
    static let secondaryKey = "translation.secondaryLanguage"
    static let automaticTarget = "auto"

    let primary: TranslationLanguage
    let secondary: TranslationLanguage

    init(primary: TranslationLanguage, secondary: TranslationLanguage) {
        self.primary = primary
        if Self.matches(primary, secondary) {
            self.secondary = Self.matches(primary, .english) ? .chinese : .english
        } else {
            self.secondary = secondary
        }
    }

    init(defaults: UserDefaults = .standard) {
        let primary = defaults.string(forKey: Self.primaryKey).flatMap(TranslationLanguage.init(rawValue:)) ?? .chinese
        let secondary = defaults.string(forKey: Self.secondaryKey).flatMap(TranslationLanguage.init(rawValue:)) ?? .english
        self.init(primary: primary, secondary: secondary)
    }

    func target(for source: TranslationLanguage?) -> TranslationLanguage {
        if let source, Self.matches(source, primary) { return secondary }
        return primary
    }

    func direction(text: String, source: TranslationLanguage?, targetID: String) -> TranslationDirection {
        let automatic = targetID == Self.automaticTarget
        let target = automatic ? self.target(for: source ?? Self.detect(text)) : TranslationLanguage(rawValue: targetID) ?? primary
        return TranslationDirection(source: source, target: target, automaticallySelectedTarget: automatic)
    }

    static func detect(_ text: String) -> TranslationLanguage? {
        NLLanguageRecognizer.dominantLanguage(for: text).flatMap { TranslationLanguage(rawValue: $0.rawValue) }
    }

    static func matches(_ left: TranslationLanguage, _ right: TranslationLanguage) -> Bool {
        let a = Locale.Language(identifier: Locale.Language(identifier: left.rawValue).maximalIdentifier)
        let b = Locale.Language(identifier: Locale.Language(identifier: right.rawValue).maximalIdentifier)
        return a.languageCode == b.languageCode && a.script == b.script
    }
}

struct TranslationDirection: Equatable, Sendable {
    let source: TranslationLanguage?
    let target: TranslationLanguage
    let automaticallySelectedTarget: Bool

    func request(text: String) -> TranslationComparisonRequest {
        TranslationComparisonRequest(text: text, sourceLanguage: source?.rawValue, targetLanguage: target.rawValue,
                                     automaticallySelectedTarget: automaticallySelectedTarget)
    }
}

struct PreferredTranslationLanguages: DynamicProperty {
    @AppStorage(TranslationLanguagePair.primaryKey) var primary: TranslationLanguage = .chinese
    @AppStorage(TranslationLanguagePair.secondaryKey) var secondary: TranslationLanguage = .english

    var pair: TranslationLanguagePair { TranslationLanguagePair(primary: primary, secondary: secondary) }
}

struct TranslationTargetPicker: View {
    @Environment(\.locale) private var locale
    @Binding var selection: String
    let resolved: TranslationLanguage

    var body: some View {
        Picker("Target", selection: $selection) {
            if selection == TranslationLanguagePair.automaticTarget {
                Text("Automatic · \(resolved.title(in: locale))").tag(TranslationLanguagePair.automaticTarget)
            } else {
                Text("Automatic").tag(TranslationLanguagePair.automaticTarget)
            }
            ForEach(TranslationLanguage.allCases) { Text($0.title(in: locale)).tag($0.rawValue) }
        }
    }
}
