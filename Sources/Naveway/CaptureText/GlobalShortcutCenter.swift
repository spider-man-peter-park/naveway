import AppKit
import Combine
import SwiftUI

enum NavewayShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case selection, input, clipboard, screenOCR, silentSelection, silentField, capture, recording, ruler
    case screenTranslation, originalImageTranslation, quickOCR, recognizeScreen
    case captureWindow, captureFocusedWindow, recognizeImageFiles, clipboardOCR, scrollRegion, scrollWindow
    case recognizeWindow, pinClipboard
    case copyWindowText, toggleScreenTextAccumulation, toggleScreenTextLines, toggleAutomaticOCRReading, clearScreenTextCollection
    case recordDisplay, recordRegion, recordWindow, recordApplication

    var recordingMode: RecordingSourceMode? {
        switch self {
        case .recordDisplay: .display
        case .recordRegion: .region
        case .recordWindow: .window
        case .recordApplication: .application
        default: nil
        }
    }

    var id: Self { self }
    var storageKey: String { "naveway.shortcut." + rawValue }
    var title: String {
        switch self {
        case .selection: "Translate Selected Text"
        case .input: "Open Translation Input"
        case .clipboard: "Translate Clipboard"
        case .screenOCR: "Copy Screen Text"
        case .copyWindowText: "Copy Window Text"
        case .toggleScreenTextAccumulation: "Toggle Screen Text Accumulation"
        case .toggleScreenTextLines: "Toggle Screen Text Line Breaks"
        case .toggleAutomaticOCRReading: "Toggle Automatic OCR Reading"
        case .clearScreenTextCollection: "Clear Collected OCR Text"
        case .silentSelection: "Replace Selected Text with Translation"
        case .silentField: "Translate Focused Input Field in Place"
        case .capture: "Take Screenshot"
        case .recording: "Open Screen Recorder"
        case .recordDisplay: "Record a Display…"
        case .recordRegion: "Record a Region…"
        case .recordWindow: "Record a Window…"
        case .recordApplication: "Record an Application…"
        case .ruler: "Open Screen Ruler"
        case .screenTranslation: "Translate Screenshot…"
        case .originalImageTranslation: "Translate Captured Image…"
        case .quickOCR: "Open Quick OCR"
        case .recognizeScreen: "Recognize Screen…"
        case .recognizeWindow: "Recognize Window…"
        case .captureWindow: "Capture Window…"
        case .captureFocusedWindow: "Capture Focused Window"
        case .recognizeImageFiles: "Recognize Images…"
        case .clipboardOCR: "Recognize Clipboard Image"
        case .scrollRegion: "Scroll a Region…"
        case .scrollWindow: "Scroll a Window…"
        case .pinClipboard: "Pin Screenshot or Clipboard"
        }
    }

    var defaultBinding: TranslationShortcutConfiguration {
        var value = TranslationShortcutConfiguration.standard
        value.enabled = self == .selection
        return value
    }

    var requiredPermission: NavewayPermission? {
        switch self {
        case .selection, .silentSelection, .silentField:
            .accessibility
        case .screenOCR, .copyWindowText, .recognizeScreen, .recognizeWindow, .screenTranslation, .originalImageTranslation,
             .capture, .captureWindow, .captureFocusedWindow, .scrollRegion, .scrollWindow,
             .recordDisplay, .recordRegion, .recordWindow, .recordApplication:
            .screenRecording
        case .input, .clipboard, .recording, .ruler, .quickOCR, .recognizeImageFiles, .clipboardOCR, .pinClipboard,
             .toggleScreenTextAccumulation, .toggleScreenTextLines, .toggleAutomaticOCRReading, .clearScreenTextCollection:
            nil
        }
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
    struct Conflict: LocalizedError {
        let action: NavewayShortcutAction
        var errorDescription: String? { "This shortcut is assigned to \(action.title). Choose a different combination." }
    }

    typealias BindingValue = TranslationShortcutConfiguration
    typealias Register = (NavewayShortcutAction, BindingValue, @escaping () -> Void) throws -> Void
    @Published private(set) var bindings: [NavewayShortcutAction: BindingValue] = [:]
    @Published private(set) var errors: [NavewayShortcutAction: any Error] = [:]
    @Published private(set) var active: Set<NavewayShortcutAction> = []
    var recordingChord: ((BindingValue) -> Void)?
    private var dispatch: ((NavewayShortcutAction) -> Void)?
    private let register: Register
    private let defaults: UserDefaults
    private var restoreObserver: AnyCancellable?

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
        for action in NavewayShortcutAction.allCases { bindings[action] = savedBinding(for: action) }
        restoreObserver = NotificationCenter.default.publisher(for: TranslationSettingsProfile.didRestore, object: defaults)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadSavedBindings() }
    }

    private func savedBinding(for action: NavewayShortcutAction) -> BindingValue {
        let bytes = defaults.data(forKey: action.storageKey) ?? (action == .selection ? defaults.data(forKey: BindingValue.storageKey) : nil)
        let saved = bytes.flatMap { try? JSONDecoder().decode(BindingValue.self, from: $0) }
        if let saved, saved.isValid { return saved }
        return action.defaultBinding
    }

    private func reloadSavedBindings() {
        let changes = NavewayShortcutAction.allCases.filter { bindings[$0] != savedBinding(for: $0) }
        for action in changes {
            if var current = bindings[action], active.contains(action) {
                current.enabled = false
                do { try install(current, for: action) }
                catch { errors[action] = error; continue }
            }
            bindings[action] = savedBinding(for: action)
            // An inactive binding can still have a registration error. A
            // disabled replacement will not go through install() in start().
            errors[action] = nil
        }
        if let dispatch { start(dispatch) }
    }

    func start(_ dispatch: @escaping (NavewayShortcutAction) -> Void) {
        self.dispatch = dispatch
        for action in NavewayShortcutAction.allCases where !active.contains(action) {
            guard let configuration = bindings[action], configuration.enabled else { continue }
            do { try install(configuration, for: action) } catch { errors[action] = error }
        }
    }

    func apply(_ newValue: BindingValue, to action: NavewayShortcutAction) throws {
        do {
            let encoded = try newValue.encoded()
            try install(newValue, for: action)
            bindings[action] = newValue
            defaults.set(encoded, forKey: action.storageKey)
        } catch {
            errors[action] = error
            throw error
        }
    }

    private func install(_ value: BindingValue, for action: NavewayShortcutAction) throws {
        guard value.isValid else { throw SelectionShortcut.RegistrationError.invalid }
        if value.enabled, let other = NavewayShortcutAction.allCases.first(where: {
            $0 != action && active.contains($0) && bindings[$0] == value
        }) {
            throw Conflict(action: other)
        }
        try register(action, value) { [weak self] in
            guard let self else { return }
            if let recordingChord { recordingChord(value) }
            else if let recorder = NSApp?.keyWindow?.firstResponder as? ShortcutKeyRecorder.KeyView,
                    let reportConflict = recorder.onRegisteredShortcut { reportConflict() }
            else { dispatch?(action) }
        }
        if value.enabled { active.insert(action) } else { active.remove(action) }
        errors[action] = nil
    }
}

@MainActor
@Observable
final class CaptureShortcutInbox {
    enum Command: Equatable {
        case capture, ruler, window, focusedWindow(FocusedCaptureWindow?), scrollRegion, scrollWindow
        case preview(ScreenshotNotification)
    }
    let previews = ScreenshotPreviews()
    struct Request {
        let id = UUID()
        let command: Command
        let sourceApplication: NSRunningApplication?
    }
    private(set) var request: Request?
    @ObservationIgnored private var screenshotPin: ScreenshotPinRequest?
    @ObservationIgnored private weak var screenshotActions: CaptureQuickActionsPanel?
    func send(_ command: Command, returningTo sourceApplication: NSRunningApplication? = nil) {
        request = Request(command: command, sourceApplication: sourceApplication)
    }
    func consume() -> Command? {
        defer { request = nil }
        return request?.command
    }

    func beginScreenshot(shortcut: String?) -> ScreenshotPinRequest? {
        guard let shortcut else { return nil }
        let request = ScreenshotPinRequest(shortcut: shortcut)
        screenshotPin = request
        return request
    }

    func endScreenshot(_ request: ScreenshotPinRequest?) {
        if screenshotPin === request { screenshotPin = nil }
    }

    func registerScreenshotActions(_ panel: CaptureQuickActionsPanel) {
        screenshotActions = panel
    }

    func pinScreenshot() -> Bool {
        guard let screenshotPin else { return screenshotActions?.pinIfFocused() == true }
        screenshotPin.pin()
        return true
    }
}
