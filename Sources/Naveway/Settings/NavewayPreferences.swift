import AppKit
import Foundation

enum NavewayLanguage: String, CaseIterable, Identifiable {
    case system, english = "en", simplifiedChinese = "zh-Hans"
    var id: Self { self }
    var name: String {
        switch self { case .system: "System"; case .english: "English"; case .simplifiedChinese: "简体中文" }
    }
    func identifier(preferred: [String] = Locale.preferredLanguages) -> String {
        guard self == .system else { return rawValue }
        return Bundle.preferredLocalizations(from: ["en", "zh-Hans"], forPreferences: preferred).first ?? "en"
    }
}
enum NavewayAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var name: String { rawValue.capitalized }
    var appKit: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
final class NavewayPreferences: ObservableObject {
    static let shared = NavewayPreferences()
    private let defaults: UserDefaults
    @Published var appearance: NavewayAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: "general.appearance"); applyAppearance() }
    }
    @Published var language: NavewayLanguage {
        didSet { defaults.set(language.rawValue, forKey: "general.language") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: "general.appearance").flatMap(NavewayAppearance.init(rawValue:)) ?? .system
        language = defaults.string(forKey: "general.language").flatMap(NavewayLanguage.init(rawValue:)) ?? .system
    }
    var locale: Locale { language == .system ? .autoupdatingCurrent : Locale(identifier: language.rawValue) }
    func text(_ key: String) -> String {
        guard let url = Bundle.main.url(forResource: language.identifier(), withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
    func applyAppearance() { NSApp?.appearance = appearance.appKit }
}
