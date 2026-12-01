import AppKit
import SwiftUI

enum NavewayShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case selection, input, clipboard, screenOCR, silentSelection, silentField, capture, recording, ruler
    var id: Self { self }
    var title: String {
        switch self {
        case .selection: "Translate Selected Text"
        case .input: "Open Translation Input"
        case .clipboard: "Translate Clipboard"
        case .screenOCR: "Copy Screen Text"
        case .silentSelection: "Replace Selected Text with Translation"
        case .silentField: "Translate Focused Input Field in Place"
        case .capture: "Take Screenshot"
        case .recording: "Open Screen Recorder"
        case .ruler: "Open Screen Ruler"
        }
    }

    var defaultBinding: TranslationShortcutConfiguration {
        var value = TranslationShortcutConfiguration.standard
        value.enabled = self == .selection
        return value
    }

    var serviceRequest: NavewayScriptRequest? {
        let name: String
        switch self {
        case .silentSelection: name = "silentSelectionTranslate"
        case .silentField: name = "silentInputBoxTranslate"
        default: return nil
        }
        return NavewayScriptRequest(path: .translate, body: .init(action: name, text: nil, imageBase64: nil,
            isSilent: true, sourceLanguage: nil, targetLanguage: nil))
    }
}

@MainActor
final class GlobalShortcutCenter: ObservableObject {
    typealias BindingValue = TranslationShortcutConfiguration
    typealias Register = (NavewayShortcutAction, BindingValue, @escaping () -> Void) throws -> Void
    @Published private(set) var bindings: [NavewayShortcutAction: BindingValue] = [:]
    @Published private(set) var errors: [NavewayShortcutAction: String] = [:]
    @Published private(set) var active: Set<NavewayShortcutAction> = []
    var recordingChord: ((BindingValue) -> Void)?
    private var dispatch: ((NavewayShortcutAction) -> Void)?
    private let register: Register
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, register: Register? = nil) {
        self.defaults = defaults
        if let register { self.register = register }
        else {
            let handlers = Dictionary(uniqueKeysWithValues: NavewayShortcutAction.allCases.enumerated().map { index, action in
                (action, SelectionShortcut(signature: UInt32(0x4E410A00 + index)))
            })
            self.register = { action, configuration, fire in
                guard let handler = handlers[action] else { throw SelectionShortcut.RegistrationError.invalid }
                try handler.apply(configuration, action: fire)
            }
        }
        for action in NavewayShortcutAction.allCases {
            let bytes = defaults.data(forKey: Self.key(action)) ?? (action == .selection ? defaults.data(forKey: BindingValue.storageKey) : nil)
            let saved = bytes.flatMap { try? JSONDecoder().decode(BindingValue.self, from: $0) }
            bindings[action] = saved?.isValid == true ? saved : action.defaultBinding
        }
    }

    private static func key(_ action: NavewayShortcutAction) -> String { "naveway.shortcut." + action.rawValue }

    func start(_ dispatch: @escaping (NavewayShortcutAction) -> Void) {
        self.dispatch = dispatch
        for action in NavewayShortcutAction.allCases where !active.contains(action) {
            guard let configuration = bindings[action], configuration.enabled else { continue }
            do { try install(configuration, for: action) } catch { errors[action] = error.localizedDescription }
        }
    }

    func apply(_ newValue: BindingValue, to action: NavewayShortcutAction) throws {
        do {
            let encoded = try newValue.encoded()
            try install(newValue, for: action)
            bindings[action] = newValue
            defaults.set(encoded, forKey: Self.key(action))
        } catch {
            errors[action] = error.localizedDescription
            throw error
        }
    }

    private func install(_ value: BindingValue, for action: NavewayShortcutAction) throws {
        guard value.isValid else { throw SelectionShortcut.RegistrationError.invalid }
        if value.enabled, let other = NavewayShortcutAction.allCases.first(where: {
            $0 != action && active.contains($0) && bindings[$0] == value
        }) {
            throw NSError(domain: "Naveway.Shortcut", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "This shortcut is assigned to \(other.title). Choose a different combination."])
        }
        try register(action, value) { [weak self] in
            guard let self else { return }
            if let recordingChord { recordingChord(value) }
            else { dispatch?(action) }
        }
        if value.enabled { active.insert(action) } else { active.remove(action) }
        errors[action] = nil
    }
}

@MainActor
@Observable
final class CaptureShortcutInbox {
    enum Command { case capture, ruler }
    struct Request { let id = UUID(); let command: Command }
    private(set) var request: Request?
    func send(_ command: Command) { request = Request(command: command) }
    func consume() -> Command? {
        defer { request = nil }
        return request?.command
    }
}
