import AppKit
import Carbon.HIToolbox
import SwiftUI

enum PinAppearance {
    static let opacityKey = "pins.defaultOpacity"
    static let shadowKey = "pins.defaultShadow"
    static let gridKey = "pins.showTransparencyGrid"
    static let opacities = [1.0, 0.75, 0.5, 0.25]

    static func opacity(in defaults: UserDefaults) -> Double {
        let stored = defaults.double(forKey: opacityKey)
        return opacities.contains(stored) ? stored : 1
    }

    static let showsZoomKey = "pins.showZoom"
    static let showsCloseButtonKey = "pins.showCloseButton"
    static let showsOCRButtonKey = "pins.showOCRButton"
    static let recognizeOnContextClickKey = "pins.recognizeOnContextClick"
    static let showsZoomByDefault = true
    static let showsCloseButtonByDefault = true
    static let showsOCRButtonByDefault = true

    static func showsCloseButton(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: showsCloseButtonKey) as? Bool ?? showsCloseButtonByDefault
    }
}

struct PinCloseShortcut: Codable, Equatable, Sendable {
    static let storageKey = "pins.closeShortcut.v1"
    static let standard = Self(keyCode: UInt16(Key.w.rawValue), modifiers: .command)
    typealias Key = TranslationShortcutConfiguration.Key
    typealias Modifiers = TranslationShortcutConfiguration.Modifiers

    let keyCode: UInt16
    let modifiers: Modifiers

    private var key: Key? { Key(rawValue: UInt32(keyCode)) }

    var label: String {
        modifiers.glyphs + (keyCode == UInt16(kVK_Escape) ? "⎋" : key?.label ?? "")
    }

    private var isValid: Bool {
        guard modifiers.isSubset(of: [.command, .control, .option, .shift]) else { return false }
        if keyCode == UInt16(kVK_Escape) { return true }
        guard let key else { return false }
        if key == .t && modifiers.isEmpty { return false }
        if modifiers == .command && [Key.a, .c, .q].contains(key) { return false }
        return true
    }

    static func recorded(from event: NSEvent) -> Self? {
        guard event.type == .keyDown, !event.isARepeat else { return nil }
        let shortcut = Self(keyCode: event.keyCode, modifiers: Modifiers(eventFlags: event.modifierFlags))
        return shortcut.isValid ? shortcut : nil
    }

    static func load(_ data: Data?) -> Self {
        guard let data, let decoded = try? JSONDecoder().decode(Self.self, from: data), decoded.isValid else { return .standard }
        return decoded
    }

    func matches(_ event: NSEvent) -> Bool {
        event.keyCode == keyCode && Modifiers(eventFlags: event.modifierFlags) == modifiers
    }
}

struct PinTextOptions {
    static let ignoreFormattingKey = "pins.ignoreFormatting"
    static let fontSizeKey = "pins.plainTextFontSize"
    static let fontSizes = 10...36
    static let defaultFontSize = 14

    static let asImageKey = "pins.clipboardTextAsImage"
    static let widthKey = "pins.textPageWidth"
    static let marginKey = "pins.textPageMargin"
    static let widths = 160...1280
    static let margins = 0...64
    static let defaultWidth = 560
    static let defaultMargin = 16

    let asImage: Bool
    let width: Int
    let margin: Int
    let ignoreFormatting: Bool
    let fontSize: Int

    init(defaults: UserDefaults) {
        asImage = defaults.bool(forKey: Self.asImageKey)
        let width = defaults.integer(forKey: Self.widthKey)
        self.width = Self.widths.contains(width) ? width : Self.defaultWidth
        let margin = defaults.object(forKey: Self.marginKey) as? Int ?? Self.defaultMargin
        self.margin = Self.margins.contains(margin) ? margin : Self.defaultMargin
        ignoreFormatting = defaults.bool(forKey: Self.ignoreFormattingKey)
        let saved = defaults.integer(forKey: Self.fontSizeKey)
        fontSize = Self.fontSizes.contains(saved) ? saved : Self.defaultFontSize
    }

    func plainText(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(fontSize)), .foregroundColor: NSColor.labelColor
        ])
    }
}

struct PinTextPreferences: View {
    @AppStorage(PinTextOptions.asImageKey) private var asImage = false
    @AppStorage(PinTextOptions.widthKey) private var width = PinTextOptions.defaultWidth
    @AppStorage(PinTextOptions.marginKey) private var margin = PinTextOptions.defaultMargin
    @AppStorage(PinTextOptions.ignoreFormattingKey) private var ignoreFormatting = false
    @AppStorage(PinTextOptions.fontSizeKey) private var fontSize = PinTextOptions.defaultFontSize

    var body: some View {
        Section("Clipboard Text Pins") {
            Toggle("Ignore Clipboard Formatting", isOn: $ignoreFormatting)
            Stepper(value: $fontSize, in: PinTextOptions.fontSizes) {
                LabeledContent("Plain Text Size") { Text("\(fontSize) pt").monospacedDigit() }
            }
            Toggle("Pin Clipboard Text as an Image", isOn: $asImage)
            if asImage {
                Stepper(value: $width, in: PinTextOptions.widths, step: 20) {
                    LabeledContent("Maximum Text Width") { Text("\(width) pt").monospacedDigit() }
                }
                Stepper(value: $margin, in: PinTextOptions.margins, step: 2) {
                    LabeledContent("Page Margins") { Text("\(margin) pt").monospacedDigit() }
                }
                Text("Text images follow your Closed Image Pins history setting. Applying annotations removes the original text from the pin.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("New text pins use this size unless they keep the original formatting.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PinHistoryOptions: View {
    @AppStorage(PinHistory.enabledKey) private var enabled = false
    @AppStorage(PinHistory.limitKey) private var stored = 0

    private var customLimit: Int? { PinHistory.customLimit(stored) }

    var body: some View {
        Toggle("Keep closed image pins on this Mac", isOn: $enabled)
        if enabled {
            Toggle("Pause Saving at a Custom Limit", isOn: Binding(
                get: { customLimit != nil },
                set: { stored = $0 ? PinHistory.standardCount : 0 }
            ))
            if let count = customLimit {
                Stepper(value: Binding(get: { count }, set: { stored = $0 }), in: PinHistory.countRange) {
                    LabeledContent("Maximum Saved Pins") { Text(count, format: .number).monospacedDigit() }
                }
                Text("Saving pauses at this count or 250 MB. Lowering the limit keeps existing pins.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Older saved pins are replaced automatically at 30 pins or 250 MB.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PinPreferencesPane: View {
    @AppStorage(PinAppearance.opacityKey) private var opacity = 1.0
    @AppStorage(PinAppearance.shadowKey) private var shadow = true
    @AppStorage(PinAppearance.gridKey) private var showsGrid = false
    @AppStorage(PinAppearance.showsZoomKey) private var showsZoom = PinAppearance.showsZoomByDefault
    @AppStorage(PinAppearance.showsCloseButtonKey) private var showsCloseButton = PinAppearance.showsCloseButtonByDefault
    @AppStorage(PinAppearance.showsOCRButtonKey) private var showsOCRButton = PinAppearance.showsOCRButtonByDefault
    @AppStorage(PinAppearance.recognizeOnContextClickKey) private var recognizeOnContextClick = false
    @AppStorage(PinCloseShortcut.storageKey) private var shortcutData = Data()
    @ViewState private var recording = false
    @ViewState private var shortcutError: LocalizedStringKey?

    var body: some View {
        Form {
            Section("Pin Appearance") {
                Toggle("Show Zoom Percentage", isOn: $showsZoom)
                Toggle("Show Pin Close Button", isOn: $showsCloseButton)
                Toggle("Show OCR Button on Image Pins", isOn: $showsOCRButton)
                Toggle("Show a Grid Behind Transparent Pixels", isOn: $showsGrid)
                Toggle("Show Shadows on New Pins", isOn: $shadow)
                Stepper(value: $opacity, in: 0.25...1, step: 0.25) {
                    LabeledContent("Default Pin Opacity") { Text(opacity, format: .percent).monospacedDigit() }
                }
            }
            PinTextPreferences()
            Section("Closed Image Pins") {
                PinHistoryOptions()
                Button("Open Pins Library…") { PinLibrary.shared.openLibrary?() }
            }
            Section {
                Toggle("Recognize Text on Right-Click", isOn: $recognizeOnContextClick)
            } header: {
                Text("Pin OCR")
            } footer: {
                Text("Right-click or Control-click a still image or paused GIF to recognize text on this Mac. Choose Copy Recognized Text to copy the result.")
            }
            Section {
                LabeledContent("Close Focused Pin", value: PinCloseShortcut.load(shortcutData).label)
                HStack {
                    Button(LocalizedStringKey(recording ? "Cancel recording" : "Record shortcut…")) {
                        recording.toggle()
                        shortcutError = nil
                    }
                    Button("Restore Default") {
                        shortcutData = Data()
                        recording = false
                        shortcutError = nil
                    }
                }
                if recording {
                    ShortcutKeyRecorder(onKey: record) {
                        shortcutError = "This key combination is already a global Naveway shortcut."
                    }
                    .frame(width: 1, height: 1)
                    Text("Press the shortcut to close a pin.")
                }
                if let shortcutError {
                    Text(shortcutError).foregroundStyle(.secondary)
                }
            } header: {
                Text("Pin Shortcut")
            } footer: {
                Text("This shortcut closes the focused pin. Command–W also closes a pin.")
            }
        }
        .navewaySettingsForm()
    }

    private func record(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        guard let shortcut = PinCloseShortcut.recorded(from: event),
              let encoded = try? JSONEncoder().encode(shortcut) else {
            shortcutError = "Choose Escape, a letter, a digit or F1–F12 that is available in pins."
            return
        }
        shortcutData = encoded
        recording = false
        shortcutError = nil
    }
}
