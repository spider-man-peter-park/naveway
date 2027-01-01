import AppKit
import SwiftUI
import Testing
@testable import Naveway

struct QuickTranslationSizingTests {
    private let visible = CGRect(x: -1280, y: -120, width: 1280, height: 800)
    private let frame = CGRect(x: -920, y: 380, width: 470, height: 220)

    @MainActor @Test func speechSheetWrapsLongMissingProvidersWithoutReplacingTheSavedVoice() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BobPluginStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        let saved = SavedTranslation(id: UUID(), source: "original", result: "result", provider: "Apple",
                                     language: "en", sourceLanguage: "zh-Hans", favorite: false)
        let unavailable = "dev.test." + String(repeating: "long-name.", count: 8) + "voice"
        for language in ["en", "zh-Hans"] {
            func size(_ value: String) -> CGSize {
                defaults.set(value, forKey: SpeechPlayback.serviceKey)
                let view = TranslationSpeechSheet(entry: saved, store: store, done: {})
                    .defaultAppStorage(defaults)
                    .environment(\.locale, Locale(identifier: language))
                return NSHostingView(rootView: view).fittingSize
            }
            let system = size("")
            let missing = size(unavailable)
            #expect(missing.width <= 420 && missing.width >= QuickTranslationSizing.minimum.width)
            #expect(missing.height > system.height)
            #expect(defaults.string(forKey: SpeechPlayback.serviceKey) == unavailable)
        }
    }

    @MainActor @Test func speechSheetKeepsTheControlsWithinTheMinimumQuickWindowWidth() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(String(repeating: "voice.", count: 16), forKey: SpeechPlayback.serviceKey)
        let store = BobPluginStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        let saved = SavedTranslation(id: UUID(), source: "hello", result: "こんにちは", provider: "Apple",
                                     language: "ja", favorite: false)
        let width = QuickTranslationSizing.minimum.width
        let sheet = TranslationSpeechSheet(entry: saved, store: store, done: {})
            .defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: "en"))
        let regular = NSHostingView(rootView: sheet).fittingSize
        let narrow = NSHostingView(rootView: sheet.frame(width: width)).fittingSize
        #expect(narrow.width == width)
        #expect(narrow.height > regular.height)
    }

    private struct Input: View {
        let text: String
        let size: CGFloat
        @FocusState private var editing: Bool

        var body: some View {
            QuickTranslationInputField(text: .constant(text), pointSize: size, focused: $editing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 392)
        }
    }

    @MainActor @Test func multilineInputGrowsThroughTheFifthLineThenScrollsInWholeLines() {
        for points in QuickTranslationTextSize.range {
            let size = CGFloat(points)
            func height(_ lines: Int) -> CGFloat {
                let text = Array(repeating: "Naveway", count: lines).joined(separator: "\n")
                return NSHostingView(rootView: Input(text: text, size: size)).fittingSize.height
            }
            let four = height(4)
            let five = height(5)
            let six = height(6)
            let line = NSHostingView(rootView: Text(verbatim: "Naveway").font(.system(size: size))).fittingSize.height
            let ten = height(10)
            let one = height(1)
            let two = height(2)
            #expect(five - four == line, "Font size \(points)")
            #expect(six - five == line, "Font size \(points)")
            #expect(ten == six, "Font size \(points)")
            #expect(one == two, "Font size \(points), measured line height \(line)")
        }
    }

    @Test func fittingIncludesTheTitleBarAndKeepsTheTopLeftInPlace() {
        let taller = QuickTranslationSizing.fittedFrame(frame, contentHeight: 327.2, titleHeight: 24,
                                                       percent: 80, visible: visible)
        #expect(taller == CGRect(x: -920, y: 248, width: 470, height: 352))
        let shorter = QuickTranslationSizing.fittedFrame(taller, contentHeight: 196, titleHeight: 24,
                                                        percent: 80, visible: visible)
        #expect(shorter == frame)
        #expect(QuickTranslationSizing.fittedFrame(shorter, contentHeight: 196, titleHeight: 24,
                                                  percent: 80, visible: visible) == shorter)
    }

    @Test func aLongResponseUsesTheSelectedShareOfTheVisibleDisplay() {
        for limit in QuickTranslationSizing.limits {
            let fitted = QuickTranslationSizing.fittedFrame(frame, contentHeight: 20_000, titleHeight: 24,
                                                           percent: limit, visible: visible)
            #expect(visible.contains(fitted))
            #expect(fitted.height == CGFloat(limit * 8))
            #expect(fitted.width == frame.width)
        }
        #expect(QuickTranslationSizing.limits.contains(100))
        let fallback = QuickTranslationSizing.fittedFrame(frame, contentHeight: 20_000, titleHeight: 24,
                                                         percent: Int.max, visible: visible)
        #expect(fallback.height == CGFloat(QuickTranslationSizing.defaultLimit * 8))
    }

    @Test func aMovedOrRemovedDisplayNeverStrandsTheWindow() {
        let small = CGRect(x: 420, y: 10, width: 304, height: 154)
        let fitted = QuickTranslationSizing.fittedFrame(frame, contentHeight: 0, titleHeight: 22,
                                                       percent: 70, visible: small)
        #expect(fitted == small)
        let oversize = CGRect(x: -1400, y: -200, width: 1500, height: 170)
        let clamped = QuickTranslationSizing.fittedFrame(oversize, contentHeight: 500, titleHeight: 22,
                                                        percent: 70, visible: visible)
        #expect(clamped.width == visible.width)
        #expect(clamped.minY == visible.minY)
        #expect(visible.contains(clamped))
    }

    @MainActor @Test func widthPickerKeepsDraggedWidthsAndUsesTheSameValueAsTheNextOpening() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let presets = QuickTranslationSizing.widthPresets
        #expect(presets == presets.sorted() && Set(presets).count == presets.count)
        #expect(presets.contains(QuickTranslationSizing.defaultWidth))
        for width in presets + [633.5] {
            QuickTranslationSizing.rememberWidth(width, in: defaults)
            for language in ["en", "zh-Hans"] {
                let view = TranslationWidthPicker()
                    .defaultAppStorage(defaults)
                    .environment(\.locale, Locale(identifier: language))
                let host = NSHostingView(rootView: view)
                #expect(host.fittingSize.width > 0 && host.fittingSize.width < 420)
                let reopened = QuickTranslationSizing.initialSize(in: defaults)
                #expect(Double(reopened.width) == width)
            }
        }
        for invalid in [Double.nan, .infinity, 0, 344, 32_769] {
            #expect(QuickTranslationSizing.effectiveWidth(invalid) == QuickTranslationSizing.defaultWidth)
        }
    }

    @Test func onlyAValidUserWidthPersistsAcrossAutomaticHeightAndPositionChanges() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(QuickTranslationSizing.initialSize(in: defaults).width == 420)
        QuickTranslationSizing.rememberWidth(633, in: defaults)
        for value: CGFloat in [.nan, .infinity, -200, 20, 1_000_000] {
            QuickTranslationSizing.rememberWidth(value, in: defaults)
        }
        QuickTranslationSizing.remember(frame, in: defaults)
        #expect(QuickTranslationSizing.initialSize(in: defaults).width == 633)
        #expect(QuickTranslationSizing.lastOrigin(for: 500, in: defaults) == CGPoint(x: frame.minX, y: frame.maxY - 500))
        #expect(QuickTranslationSizing.lastOrigin(for: 760, displays: [visible], in: defaults)?.y == visible.minY)
        defaults.removeObject(forKey: QuickTranslationSizing.lastHeightKey)
        #expect(QuickTranslationSizing.lastOrigin(for: 500, in: defaults) == frame.origin)
        defaults.set(-1, forKey: QuickTranslationSizing.widthKey)
        #expect(QuickTranslationSizing.initialSize(in: defaults).width == 420)
    }

    @Test func restoringHeightCannotSwitchToAnotherDisplayOrReviveADetachedOrigin() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let lower = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let upper = CGRect(x: 0, y: 800, width: 1200, height: 900)
        let screens = [(frame: lower, visible: lower), (frame: upper, visible: upper.insetBy(dx: 0, dy: 60))]
        let cursor = CGPoint(x: 50, y: 50)
        let size = CGSize(width: 420, height: 260)
        func reopened() -> CGRect? {
            let origin = QuickTranslationSizing.lastOrigin(for: size.height, displays: [lower, upper], in: defaults)
            return ScriptPanelLocation.last.frame(size: size, cursor: cursor, screens: screens,
                                                  menuBarHeight: 24, lastOrigin: origin)
        }
        // The Dock now occupies part of the original screen's saved position.
        QuickTranslationSizing.remember(CGRect(x: 50, y: 805, width: 420, height: 180), in: defaults)
        #expect(reopened()?.origin == CGPoint(x: 50, y: 860))
        // A taller old window straddled the shared edge. Keep its origin on the original display.
        QuickTranslationSizing.remember(CGRect(x: 50, y: 600, width: 420, height: 550), in: defaults)
        #expect(reopened()?.origin == CGPoint(x: 50, y: 540))
        // Do not adjust an absent third display's origin back into the upper display.
        QuickTranslationSizing.remember(CGRect(x: 50, y: 1705, width: 420, height: 180), in: defaults)
        #expect(reopened()?.origin == CGPoint(x: 390, y: 270))
    }

    @MainActor @Test func backupsTransferTheLimitWithoutChangingDeviceGeometryOrOlderProfiles() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        QuickTranslationSizing.rememberWidth(625, in: defaults)
        QuickTranslationSizing.remember(frame, in: defaults)
        let key = QuickTranslationSizing.limitKey
        defaults.set(100, forKey: key)
        let profile = TranslationSettingsProfile.capture(from: defaults)
        #expect(profile.values[key] == .number(100))
        #expect(profile.values[QuickTranslationSizing.widthKey] == nil)
        #expect(profile.values[QuickTranslationSizing.lastHeightKey] == nil)
        defaults.set(40, forKey: key)
        try TranslationSettingsProfile(values: profile.values.filter { $0.key != key }).apply(to: defaults)
        #expect(defaults.integer(forKey: key) == 40)
        #expect(throws: SettingsBackupError.invalidContents) {
            try TranslationSettingsProfile(values: [key: .number(101)]).apply(to: defaults)
        }
        #expect(defaults.integer(forKey: key) == 40)
        try profile.apply(to: defaults)
        #expect(defaults.integer(forKey: key) == 100)
        #expect(QuickTranslationSizing.initialSize(in: defaults).width == 625)
    }
}
