import AppKit
import Combine
import Foundation
import SwiftUI

enum NavewayLanguage: String, CaseIterable, Identifiable {
    case system, english = "en", simplifiedChinese = "zh-Hans"
    var id: Self { self }
    var name: String {
        switch self { case .system: "System"; case .english: "English"; case .simplifiedChinese: "简体中文" }
    }
    static func saved(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: "general.language").flatMap(Self.init(rawValue:)) ?? .system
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
    nonisolated static let menuBarOnlyKey = "general.menuBarOnly"
    private let defaults: UserDefaults
    @Published var appearance: NavewayAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: "general.appearance"); applyAppearance() }
    }
    @Published var language: NavewayLanguage {
        didSet { defaults.set(language.rawValue, forKey: "general.language") }
    }
    @Published private(set) var menuBarOnly: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: "general.appearance").flatMap(NavewayAppearance.init(rawValue:)) ?? .system
        language = .saved(in: defaults)
        menuBarOnly = defaults.bool(forKey: Self.menuBarOnlyKey)
    }

    func reloadInterface() {
        let nextAppearance = defaults.string(forKey: "general.appearance").flatMap(NavewayAppearance.init(rawValue:)) ?? .system
        let nextLanguage = NavewayLanguage.saved(in: defaults)
        if appearance != nextAppearance { appearance = nextAppearance }
        if language != nextLanguage { language = nextLanguage }
        let nextMenuBarOnly = defaults.bool(forKey: Self.menuBarOnlyKey)
        if menuBarOnly != nextMenuBarOnly {
            menuBarOnly = nextMenuBarOnly
            if let app = NSApp { applyActivationPolicy(to: app) }
        }
    }

    @discardableResult func setMenuBarOnly(_ enabled: Bool, in app: NSApplication) -> Bool {
        guard Self.applyActivationPolicy(menuBarOnly: enabled, to: app) else { return false }
        menuBarOnly = enabled
        defaults.set(enabled, forKey: Self.menuBarOnlyKey)
        return true
    }

    func applyActivationPolicy(to app: NSApplication) {
        Self.applyActivationPolicy(menuBarOnly: menuBarOnly, to: app)
    }

    @discardableResult private static func applyActivationPolicy(menuBarOnly: Bool, to app: NSApplication) -> Bool {
        let policy: NSApplication.ActivationPolicy = menuBarOnly ? .accessory : .regular
        return app.activationPolicy() == policy || app.setActivationPolicy(policy)
    }

    var locale: Locale { language == .system ? .autoupdatingCurrent : Locale(identifier: language.rawValue) }
    func text(_ key: String) -> String {
        Self.text(key, in: language)
    }

    nonisolated static func text(_ key: String, in language: NavewayLanguage) -> String {
        guard let url = Bundle.main.url(forResource: language.identifier(), withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    func bindTitle(_ key: String, to window: NSWindow) -> AnyCancellable {
        $language.removeDuplicates().sink { [weak window] language in
            window?.title = Self.text(key, in: language)
        }
    }

    func applyAppearance() { NSApp?.appearance = appearance.appKit }
}

private struct NavewayLocaleModifier: ViewModifier {
    @ObservedObject private var preferences = NavewayPreferences.shared

    func body(content: Content) -> some View {
        content.environment(\.locale, preferences.locale)
    }
}

extension View {
    @MainActor func navewayLocale() -> some View {
        modifier(NavewayLocaleModifier())
    }

    // SwiftUI can revert to the system language in a separate hosting window.
    @MainActor func navewayPopover<Content: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        popover(isPresented: isPresented) { content().navewayLocale() }
    }

    @MainActor func navewaySheet<Content: View>(
        isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) { content().navewayLocale() }
    }

    @MainActor func navewaySheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item, onDismiss: onDismiss) { content($0).navewayLocale() }
    }
}
