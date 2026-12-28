import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI
import Testing
@testable import Naveway

struct QuickTranslationWindowTests {
    private final class ClickTarget: NSPanel {
        var clicks = 0
        override func sendEvent(_ event: NSEvent) {
            if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { clicks += 1 }
        }
    }

    @MainActor private final class PressFixture {
        let panel: QuickToolPanel
        let target: ClickTarget

        init() {
            _ = NSApplication.shared
            panel = QuickToolPanel(contentRect: CGRect(x: 130, y: 120, width: 310, height: 180),
                                   styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            target = ClickTarget(contentRect: CGRect(x: 540, y: 160, width: 90, height: 70),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            for window in [panel as NSPanel, target] {
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                window.isReleasedWhenClosed = false
                window.orderBack(nil)
            }
            panel.keepsOpen = false
            panel.monitorOutsideClicks()
        }

        func close() {
            if target.parent === panel { panel.removeChildWindow(target) }
            target.close()
            panel.close()
        }

        func click(_ type: NSEvent.EventType = .leftMouseDown, at point: CGPoint? = nil,
                   timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime + 0.01) throws {
            let location = point.map { target.convertPoint(fromScreen: $0) } ?? CGPoint(x: 9, y: 12)
            let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: timestamp, windowNumber: target.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            try #require(event.window === target)
            let previous = target.clicks
            NSApp.sendEvent(event)
            #expect(target.clicks == previous + 1)
        }
    }

    @MainActor @Test func quickPanelUsesWindowCoordinatesAtPressAndForwardsBothButtons() throws {
        let fixture = PressFixture()
        defer { fixture.close() }
        let frame = fixture.panel.frame
        try fixture.click(.rightMouseDown, at: CGPoint(x: frame.midX, y: frame.midY))
        #expect(fixture.panel.isVisible)
        try fixture.click()
        #expect(!fixture.panel.isVisible)
    }

    @MainActor @Test func quickPanelSurvivesClicksInChildWindowsAndMenus() throws {
        let fixture = PressFixture()
        defer { fixture.close() }
        fixture.panel.addChildWindow(fixture.target, ordered: .above)
        try fixture.click(.rightMouseDown)
        #expect(fixture.panel.isVisible)
        fixture.panel.removeChildWindow(fixture.target)
        fixture.target.level = .popUpMenu
        try fixture.click()
        #expect(fixture.panel.isVisible)
        fixture.target.level = .normal
        try fixture.click(.rightMouseDown)
        #expect(!fixture.panel.isVisible)
    }

    @MainActor @Test func panelDoesNotHideOnDeactivationOrDismissWhilePinnedOrWorking() throws {
        let fixture = PressFixture()
        defer { fixture.close() }
        #expect(!fixture.panel.hidesOnDeactivate)
        fixture.panel.keepsOpen = true
        try fixture.click()
        #expect(fixture.panel.isVisible)
        fixture.panel.keepsOpen = false
        fixture.panel.working = true
        try fixture.click()
        #expect(fixture.panel.isVisible)
        fixture.panel.working = false
        try fixture.click()
        #expect(!fixture.panel.isVisible)
    }

    @MainActor @Test func repeatedOCRPresentationRejectsClicksFromThePreviousPresentation() async throws {
        let fixture = PressFixture()
        defer { fixture.close() }
        let oldPress = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for: .milliseconds(5))
        fixture.panel.monitorOutsideClicks()
        try fixture.click(timestamp: oldPress)
        #expect(fixture.panel.isVisible)
        try fixture.click()
        #expect(!fixture.panel.isVisible)
    }

    @MainActor @Test func restoredUnpinnedDraftIgnoresThePressThatEndedScreenSelection() async throws {
        let fixture = PressFixture()
        defer { fixture.close() }
        let capture = QuickTranslationScreenshot()
        capture.attach(fixture.panel)
        let draft = NSTextField(string: "Draft 原文")
        fixture.panel.contentView = draft
        var selectionPress = 0.0
        try await capture.perform(authorized: true) {
            selectionPress = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .milliseconds(5))
            return nil
        } accept: { _, _ in Issue.record("A cancelled selection replaced the draft.") }
        try fixture.click(timestamp: selectionPress)
        #expect(fixture.panel.isVisible && fixture.panel.contentView === draft && draft.stringValue == "Draft 原文")
        try fixture.click()
        #expect(!fixture.panel.isVisible)
    }

    @MainActor @Test func markedTextSurvivesAnInputMethodCandidateClick() throws {
        let fixture = PressFixture()
        defer { fixture.close() }
        let editor = NSTextView(frame: fixture.panel.contentView?.bounds ?? .zero)
        fixture.panel.contentView = editor
        try #require(fixture.panel.makeFirstResponder(editor))
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        try fixture.click()
        #expect(fixture.panel.isVisible && editor.hasMarkedText())
        editor.unmarkText()
        try fixture.click()
        #expect(!fixture.panel.isVisible)
    }

    @Test func quickButtonChoicesHaveDistinctStableIdentifiersAndSafeDefaults() {
        let buttons = QuickTranslationButton.allCases
        #expect(buttons.map(\.rawValue) == [1, 2, 4, 8, 16])
        #expect(QuickTranslationButton.validSelections == Set(0...31))
        for button in buttons {
            #expect(button.isVisible(in: 0))
            #expect(!button.isVisible(in: 31))
            #expect(button.isVisible(in: -1))
            #expect(button.isVisible(in: 63))
        }
    }

    @MainActor @Test func changingOneQuickButtonPreservesEveryOtherChoice() {
        var hidden = 0
        let selection = Binding(get: { hidden }, set: { hidden = $0 })
        for initial in QuickTranslationButton.validSelections {
            for button in QuickTranslationButton.allCases {
                hidden = initial
                let visible = button.visibility(in: selection)
                let before = visible.wrappedValue
                visible.wrappedValue = !before
                #expect(visible.wrappedValue != before)
                #expect(hidden == (initial ^ button.rawValue))
                visible.wrappedValue = before
                #expect(hidden == initial)
            }
        }
    }

    @Test func languageKeysRequireTheirExactModifiersAndDoNotRepeat() {
        let source = QuickPanelCommand(keyCode: UInt16(kVK_ANSI_1), characters: "1", modifiers: [.command, .option])
        let target = QuickPanelCommand(keyCode: UInt16(kVK_ANSI_2), characters: "2", modifiers: [.command, .option, .capsLock])
        let swap = QuickPanelCommand(keyCode: UInt16(kVK_ANSI_X), characters: "X", modifiers: [.command, .shift])
        #expect(source == .chooseSource && target == .chooseTarget && swap == .swapLanguages)
        #expect([source, target, swap].allSatisfy { $0?.repeats == false })
        #expect(QuickPanelCommand(keyCode: UInt16(kVK_ANSI_2), characters: "2", modifiers: .command) == nil)
        #expect(QuickPanelCommand(keyCode: UInt16(kVK_ANSI_1), characters: "1", modifiers: [.command, .option, .shift]) == nil)
        #expect(QuickPanelCommand(keyCode: UInt16(kVK_ANSI_X), characters: "x", modifiers: .command) == nil)
    }

    @MainActor @Test func languageKeyDispatchIsIsolatedFromOCRHeldKeysAndComposition() throws {
        _ = NSApplication.shared
        let panel = QuickToolPanel(contentRect: CGRect(x: 0, y: 0, width: 330, height: 150),
                                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let editor = NSTextView(frame: panel.contentView?.bounds ?? .zero)
        panel.contentView = editor
        try #require(panel.makeFirstResponder(editor))
        var actions: [QuickPanelCommand] = []
        panel.keyboardAction = { actions.append($0); return true }
        func key(_ repeating: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                         timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "X",
                                         charactersIgnoringModifiers: "X", isARepeat: repeating, keyCode: UInt16(kVK_ANSI_X)))
        }
        _ = panel.performKeyEquivalent(with: try key())
        #expect(actions.isEmpty)
        panel.handlesTranslationInput = true
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        _ = panel.performKeyEquivalent(with: try key())
        #expect(actions.isEmpty && editor.hasMarkedText())
        editor.unmarkText()
        #expect(try panel.performKeyEquivalent(with: key()))
        #expect(try panel.performKeyEquivalent(with: key(true)))
        #expect(actions == [.swapLanguages])
    }

    @MainActor @Test func languageSearchEditorRoutesArrowsAndReturnOutsideComposition() {
        _ = NSApplication.shared
        var steps = [Int]()
        var submissions = 0
        let search = PickerSearchField(placeholder: "Language name or code", query: .constant("pt"), step: { steps.append($0) },
                                              submit: { submissions += 1 })
        let coordinator = search.makeCoordinator()
        let field = NSTextField(string: "pt")
        let editor = NSTextView()
        func handle(_ command: Selector) -> Bool {
            coordinator.control(field, textView: editor, doCommandBy: command)
        }
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!handle(#selector(NSResponder.moveDown(_:))))
        #expect(!handle(#selector(NSResponder.insertNewline(_:))))
        #expect(steps.isEmpty && submissions == 0)
        editor.unmarkText()
        #expect(handle(#selector(NSResponder.moveDown(_:))))
        #expect(handle(#selector(NSResponder.moveUp(_:))))
        #expect(!handle(#selector(NSResponder.moveLeft(_:))))
        #expect(handle(#selector(NSResponder.insertNewline(_:))))
        #expect(steps == [1, -1] && submissions == 1)
    }

    @MainActor @Test func languageCommandsBeforeRedrawUseOnlyTheLatestMatches() async throws {
        _ = NSApplication.shared
        var submitted = [String]()
        let selection = Binding<String>(get: { "it" }, set: { submitted.append($0) })
        let root = QuickLanguageChooser(side: .target, selection: selection)
            .environment(\.locale, Locale(identifier: "en"))
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 380),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        let host = NSHostingView(rootView: root)
        panel.contentView = host
        defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        panel.orderBack(nil)
        func findField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { findField(in: $0) }.first
        }
        for _ in 0..<50 where findField(in: host) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let field = try #require(findField(in: host))
        let handler = try #require(field.delegate as? PickerSearchField.Coordinator)
        let editor = field.currentEditor() as? NSTextView ?? NSTextView()
        func change(_ value: String) {
            field.stringValue = value
            editor.string = value
            handler.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func command(_ action: Selector) -> Bool {
            handler.control(field, textView: editor, doCommandBy: action)
        }
        change("missing-language-12345")
        #expect(command(#selector(NSResponder.insertNewline(_:))))
        #expect(submitted.isEmpty)
        change("pt")
        #expect(command(#selector(NSResponder.moveDown(_:))))
        #expect(command(#selector(NSResponder.insertNewline(_:))))
        let expected = QuickLanguageSide.target.options(in: Locale(identifier: "en"), automatic: "Automatic", query: "pt")
        #expect(submitted == [expected[1].id])
    }

    @Test func fontSearchDoesNotApplyAStaleFaceOrSkipTheFirstArrow() {
        let regular = AnnotationFontFace(id: "Example-Regular", name: "Example Regular")
        let bold = AnnotationFontFace(id: "Example-Bold", name: "Example Bold")
        var results = PickerSearchResults(rows: [regular, bold], selectFirst: false)
        #expect(results.selected == nil)
        results.step(1)
        #expect(results.selected == regular)
        results.step(1)
        results.step(1)
        #expect(results.selected == bold)
        results = PickerSearchResults(query: "Regular", rows: [regular])
        #expect(results.selected == regular)
        results.selectedID = bold.id
        #expect(results.selected == nil)
        results = PickerSearchResults(query: "Missing", rows: [])
        results.step(-1)
        #expect(results.selected == nil)
    }

    @Test func clearingLanguageSearchRestoresAutomaticOrTheExplicitLanguage() {
        for side in [QuickLanguageSide.source, .target] {
            let options = side.options(in: Locale(identifier: "zh-Hans"), automatic: "自动", query: "")
            for previous in [side.automaticID, "pt-BR"] {
                var results = PickerSearchResults(rows: options, preferred: previous)
                #expect(results.selected?.id == previous)
                results = PickerSearchResults(query: "German", rows: options.filter { $0.id == "de" })
                #expect(results.selected?.id == "de")
                results = PickerSearchResults(rows: options, preferred: previous)
                #expect(results.selected?.id == previous)
            }
        }
    }

    @Test func automaticLanguageChoicesRetainTheirDistinctIdentifiers() {
        for side in [QuickLanguageSide.source, .target] {
            let rows = side.options(in: Locale(identifier: "zh-Hans"), automatic: "自动", query: "")
            #expect(rows.first?.title == "自动")
            #expect(rows.first?.id == (side == .source ? "" : "auto"))
            #expect(Set(rows.map(\.id)).count == TranslationLanguage.allCases.count + 1)
            let automatic = side.options(in: Locale(identifier: "zh-Hans"), automatic: "自动", query: "AUTOMATIC")
            #expect(automatic == Array(rows.prefix(1)))
        }
    }

    @Test func languageSearchAcceptsChineseEnglishAndRegionalCodes() {
        func search(_ text: String) -> [String] {
            QuickLanguageSide.source.options(in: Locale(identifier: "zh-Hans"), automatic: "自动", query: text).map(\.id)
        }
        #expect(search("葡萄牙 巴西") == ["pt-BR"])
        #expect(search("Portuguese BRAZIL") == ["pt-BR"])
        #expect(search("  Pt_bR ").first == "pt-BR")
        #expect(search("zh_Hans").first == "zh-Hans")
        #expect(search("sa").first == "sa")
        #expect(search("language-that-does-not-exist").isEmpty)
    }

    @Test func explicitLanguageSwapNeverRedetectsAndPreservesRegion() {
        let pair = TranslationLanguagePair(primary: .english, secondary: .chinese)
        let current = QuickLanguageSelection(source: "pt-PT", target: "pt-BR")
        let result = current.reversed(text: "", pair: pair) { _ in
            Issue.record("Manual selections must not trigger detection")
            return nil
        }
        #expect(result == .init(source: "pt-BR", target: "pt-PT"))
        #expect(result?.reversed(text: "", pair: pair) == current)
    }

    @Test func swapResolvesBothAutomaticValuesUsingTheConfiguredPair() {
        let pair = TranslationLanguagePair(primary: .french, secondary: .german)
        let automatic = QuickLanguageSelection(source: "", target: "auto")
        let primary = automatic.reversed(text: "bonjour", pair: pair, detect: { _ in .french })
        let other = automatic.reversed(text: "hello", pair: pair, detect: { _ in .english })
        #expect(primary == .init(source: "de", target: "fr"))
        #expect(other == .init(source: "fr", target: "en"))
    }

    @Test func languageSwapDoesNotGuessAnUnknownOrIdenticalSource() {
        let pair = TranslationLanguagePair(primary: .english, secondary: .chinese)
        let current = QuickLanguageSelection(source: "", target: "en")
        #expect(current.reversed(text: "", pair: pair, detect: { _ in nil }) == nil)
        #expect(current.reversed(text: "a", pair: pair, detect: { _ in .english }) == nil)
        #expect(current.reversed(text: "a", pair: pair, detect: { _ in TranslationLanguage(rawValue: "xyz") }) == nil)
        #expect(QuickLanguageSelection(source: "fr", target: "bad-ID").reversed(text: "", pair: pair) == nil)
    }

    @Test func languageSwapResolvesOnlyTheAutomaticSide() {
        let pair = TranslationLanguagePair(primary: .chinese, secondary: .english)
        let source = QuickLanguageSelection(source: "", target: "fr")
        let result = source.reversed(text: "Deutsch", pair: pair, detect: { _ in .german })
        #expect(result == .init(source: "fr", target: "de"))
        let target = QuickLanguageSelection(source: "zh-Hans", target: "auto")
        #expect(target.reversed(text: "", pair: pair) == .init(source: "en", target: "zh-Hans"))
    }

    @Test @MainActor func screenshotTranslationChecksAccessAndBusyStateBeforeHidingTheDraft() async throws {
        _ = NSApplication.shared
        let panel = QuickToolPanel(contentRect: CGRect(x: 0, y: 0, width: 350, height: 220),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let capture = QuickTranslationScreenshot()
        capture.attach(panel)
        var called = false
        await #expect(throws: CaptureAutomationSession.Failure.permission) {
            try await capture.perform(authorized: false) { called = true; return "denied" } accept: { _, _ in called = true }
        }
        panel.working = true
        await #expect(throws: QuickTranslationScreenshot.Failure.busy) {
            try await capture.perform(authorized: true) { called = true; return "busy" } accept: { _, _ in called = true }
        }
        #expect(!called && !capture.running && !panel.choosingScreenshot)
    }

    @Test @MainActor func cancelledOrEmptyScreenshotTranslationRestoresTheSamePinnedInput() async throws {
        _ = NSApplication.shared
        let panel = QuickToolPanel(contentRect: CGRect(x: 0, y: 0, width: 350, height: 220),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.keepsOpen = true
        let draft = NSTextField(string: "Draft that stays here")
        panel.contentView = draft
        panel.orderBack(nil)
        defer { panel.close() }
        let capture = QuickTranslationScreenshot()
        capture.attach(panel)
        var accepted: String?
        try await capture.perform(authorized: true) {
            #expect(!panel.isVisible && panel.choosingScreenshot && capture.running)
            return nil
        } accept: { value, _ in accepted = value }
        #expect(panel.isVisible && !panel.choosingScreenshot)
        await #expect(throws: ScreenshotTranslationOCR.Failure.empty) {
            try await capture.perform(authorized: true) { " \n " } accept: { value, _ in accepted = value }
        }
        await #expect(throws: CancellationError.self) {
            try await capture.perform(authorized: true) { throw CancellationError() } accept: { value, _ in accepted = value }
        }
        #expect(accepted == nil && !capture.running && panel.isVisible && panel.keepsOpen)
        #expect(panel.contentView === draft && draft.stringValue == "Draft that stays here")
        try await capture.perform(authorized: true) {
            "OCR text"
        } accept: { value, pinned in
            #expect(pinned)
            accepted = value
        }
        #expect(accepted == "OCR text" && !panel.isVisible && !panel.choosingScreenshot)
    }

    @Test @MainActor func screenshotTranslationIgnoresResultsAndFailuresForASupersededPanel() async throws {
        _ = NSApplication.shared
        let panel = QuickToolPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let capture = QuickTranslationScreenshot()
        try await capture.perform(authorized: true) {
            capture.attach(panel)
            return "Stale"
        } accept: { _, _ in Issue.record("Stale text replaced newer input") }
        try await capture.perform(authorized: true) {
            capture.attach(nil)
            throw ScreenshotTranslationOCR.Failure.empty
        } accept: { _, _ in Issue.record("An old failure replaced newer input") }
        #expect(!capture.running && !panel.isVisible)
    }

    @MainActor @Test func quickPanelsRouteContextClicksToVisibleEnabledTargets() throws {
        _ = NSApplication.shared
        let panel = QuickToolPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        var first = 0, second = 0
        let picker = QuickPanelSettingsTarget.Host(frame: NSRect(x: 10, y: 20, width: 90, height: 25))
        let menu = QuickPanelSettingsTarget.Host(frame: NSRect(x: 110, y: 60, width: 90, height: 25))
        picker.showSettings = { first += 1 }
        menu.showSettings = { second += 1 }
        panel.contentView?.addSubview(picker)
        panel.contentView?.addSubview(menu)
        for (target, click) in [(picker, NSEvent.EventType.rightMouseDown), (menu, .leftMouseDown)] {
            let point = target.convert(NSPoint(x: 12, y: 12), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: click, location: point, modifierFlags: click == .leftMouseDown ? .control : [],
                                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                                        eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
            target.isEnabled = false
            #expect(!target.containsClick(at: point))
            target.isEnabled = true
            target.isHidden = true
            #expect(!target.containsClick(at: point))
            target.removeFromSuperview()
        }
        #expect(first == 1 && second == 1)
    }

    @Test func onlySecondaryClicksOpenTranslationSettings() {
        #expect(QuickPanelSettingsTarget.matches(.rightMouseDown, modifiers: []))
        #expect(QuickPanelSettingsTarget.matches(.leftMouseDown, modifiers: [.control, .capsLock]))
        #expect(!QuickPanelSettingsTarget.matches(.leftMouseDown, modifiers: []))
        #expect(!QuickPanelSettingsTarget.matches(.leftMouseDown, modifiers: .command))
        #expect(!QuickPanelSettingsTarget.matches(.rightMouseUp, modifiers: []))
        #expect(!QuickPanelSettingsTarget.matches(.keyDown, modifiers: .control))
    }

    @Test func distinguishesSubmissionAndNewlinesFromOtherKeyCombinations() {
        let returnKey = UInt16(kVK_Return)
        let keypadEnter = UInt16(kVK_ANSI_KeypadEnter)
        #expect(QuickPanelCommand(keyCode: returnKey, characters: nil, modifiers: []) == .submit)
        #expect(QuickPanelCommand(keyCode: keypadEnter, characters: nil, modifiers: .numericPad) == .submit)
        #expect(QuickPanelCommand(keyCode: returnKey, characters: nil, modifiers: .shift) == .newline)
        #expect(QuickPanelCommand(keyCode: returnKey, characters: nil, modifiers: .command) == .newline)
        #expect(QuickPanelCommand(keyCode: returnKey, characters: nil, modifiers: .option) == nil)
        #expect(QuickPanelCommand(keyCode: returnKey, characters: nil, modifiers: [.command, .shift]) == nil)
    }

    @Test func usesExactWindowShortcutsAndKeepsTextSizeInRange() {
        #expect(QuickPanelCommand(keyCode: 0, characters: "s", modifiers: [.command, .capsLock]) == .favorite)
        #expect(QuickPanelCommand(keyCode: 0, characters: "s", modifiers: [.command, .option]) == nil)
        #expect(QuickPanelCommand(keyCode: 0, characters: "p", modifiers: .command) == .pin)
        #expect(QuickPanelCommand(keyCode: 0, characters: "r", modifiers: .command) == .retry)
        #expect(QuickPanelCommand(keyCode: 0, characters: "w", modifiers: .command) == .close)
        #expect(QuickPanelCommand(keyCode: UInt16(kVK_Escape), characters: nil, modifiers: []) == .close)
        #expect(QuickPanelCommand(keyCode: 0, characters: "+", modifiers: [.command, .shift]) == .largerText)
        #expect(QuickPanelCommand(keyCode: 0, characters: "=", modifiers: .command) == .largerText)
        #expect(QuickPanelCommand(keyCode: 0, characters: "-", modifiers: .command) == .smallerText)
        #expect(QuickPanelCommand(keyCode: 0, characters: "0", modifiers: .command) == .resetText)
        #expect(QuickTranslationTextSize.next(Int.max, for: .largerText) == QuickTranslationTextSize.range.upperBound)
        #expect(QuickTranslationTextSize.next(Int.min, for: .smallerText) == QuickTranslationTextSize.range.lowerBound)
        #expect(QuickTranslationTextSize.next(22, for: .resetText) == QuickTranslationTextSize.standard)
    }

    @MainActor @Test func placesThePanelNearThePointerInsideAnOffsetDisplay() {
        let visible = CGRect(x: -1280, y: 24, width: 1280, height: 720)
        let size = CGSize(width: 420, height: 320)

        let middle = QuickTranslationWindow.placement(size: size, cursor: CGPoint(x: -800, y: 580), visibleFrame: visible)
        #expect(middle.origin == CGPoint(x: -788, y: 248))

        let bottomRight = QuickTranslationWindow.placement(size: size, cursor: CGPoint(x: -16, y: 30), visibleFrame: visible)
        #expect(bottomRight.origin == CGPoint(x: -420, y: 42))
        #expect(visible.contains(bottomRight))
    }

    @MainActor @Test func fitsThePanelOnADisplaySmallerThanItsPreferredSize() {
        let visible = CGRect(x: 100, y: -160, width: 320, height: 250)
        let frame = QuickTranslationWindow.placement(size: CGSize(width: 420, height: 320),
            cursor: CGPoint(x: 210, y: -130), visibleFrame: visible)
        #expect(frame == visible)
    }

    @Test func centersRestoresAndAnchorsOnTheSelectedDisplay() {
        let display = CGRect(x: 1600, y: -200, width: 1200, height: 800)
        let size = CGSize(width: 400, height: 300)
        let cursor = CGPoint(x: 1900, y: 30)
        let center = CGRect(x: 2000, y: 50, width: 400, height: 300)
        let anchor = CGRect(x: 2650, y: 598, width: 24, height: 20)

        #expect(ScriptPanelLocation.center.frame(size: size, cursor: cursor, visibleFrame: display) == center)
        #expect(ScriptPanelLocation.statusIconBottom.frame(size: size, cursor: cursor, visibleFrame: display) == center)
        let atIcon = ScriptPanelLocation.statusIconBottom.frame(size: size, cursor: cursor,
                                                               visibleFrame: display, statusIcon: anchor)
        #expect(atIcon.origin == CGPoint(x: 2400, y: 292))
        let restored = ScriptPanelLocation.last.frame(size: size, cursor: cursor, visibleFrame: display,
                                                     lastOrigin: CGPoint(x: 1610, y: -180))
        #expect(restored.origin == CGPoint(x: 1610, y: -180))
    }

    @Test func ignoresPlaceholderStatusItemFramesAndPlacesThePanelOnThePointerDisplay() {
        let primary = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                       visible: CGRect(x: 0, y: 0, width: 1440, height: 874))
        let secondary = (frame: CGRect(x: -1000, y: -100, width: 1000, height: 1100),
                         visible: CGRect(x: -1000, y: -100, width: 1000, height: 1076))
        let screens = [primary, secondary]
        let size = CGSize(width: 300, height: 200)
        let cursor = CGPoint(x: 50, y: 70)
        let narrowPlaceholder = CGRect(x: -470, y: 974, width: 3, height: 2)
        let workspacePlaceholder = CGRect(x: -470, y: 425, width: 40, height: 24)
        let anchor = CGRect(x: -470, y: 974, width: 40, height: 24)

        let center = CGRect(x: 570, y: 337, width: 300, height: 200)
        #expect(ScriptPanelLocation.statusIconBottom.frame(size: size, cursor: cursor, screens: screens,
                                                           menuBarHeight: 26, statusIcon: narrowPlaceholder) == center)
        #expect(ScriptPanelLocation.statusIconBottom.frame(size: size, cursor: cursor, screens: screens,
                                                           menuBarHeight: 26, statusIcon: workspacePlaceholder) == center)
        #expect(ScriptPanelLocation.statusIconBottom.frame(size: size, cursor: cursor, screens: screens,
                                                           menuBarHeight: 26,
                                                           statusIcon: anchor) == CGRect(x: -600, y: 768, width: 300, height: 200))
    }

    @Test func quickToolPositionsPersistIndependentlyAndRejectInvalidCoordinates() throws {
        let domain = "naveway.quick-window." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let translation = QuickToolWindowPlacement.translation
        let ocr = QuickToolWindowPlacement.ocr
        #expect(translation.location(in: defaults) == .mouse)
        #expect(ocr.location(in: defaults) == .center)
        defaults.set(ScriptPanelLocation.last.rawValue, forKey: translation.locationKey)
        defaults.set(ScriptPanelLocation.statusIconBottom.rawValue, forKey: ocr.locationKey)
        translation.remember(CGPoint(x: -121.5, y: 52), in: defaults)
        ocr.remember(CGPoint(x: 700, y: 19.25), in: defaults)
        ocr.remember(CGPoint(x: CGFloat.infinity, y: 1), in: defaults)

        let reloaded = try #require(UserDefaults(suiteName: domain))
        #expect(translation.location(in: reloaded) == .last)
        #expect(translation.savedOrigin(in: reloaded) == CGPoint(x: -121.5, y: 52))
        #expect(ocr.location(in: reloaded) == .statusIconBottom)
        #expect(ocr.savedOrigin(in: reloaded) == CGPoint(x: 700, y: 19.25))
        defaults.set([10], forKey: ocr.originKey)
        #expect(ocr.savedOrigin(in: reloaded) == nil)
        defaults.set("unknown", forKey: ocr.locationKey)
        #expect(ocr.location(in: reloaded) == .center)
    }

    @Test func selectionAndScreenshotCanRememberTheirInputBoxesIndependently() throws {
        typealias Input = QuickTranslationInputPreferences
        let domain = "naveway.quick-fold." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("last", forKey: Input.policyKey)
        defaults.set(false, forKey: Input.expandedKey)
        for source in Input.Source.allCases {
            let inherited = Input.opening(nil, source: source, in: defaults)
            #expect(!inherited.isExpanded && inherited.storageKey == Input.expandedKey)
            defaults.set("last", forKey: source.policyKey)
            let separate = Input.opening(nil, source: source, in: defaults)
            #expect(separate.isExpanded && separate.storageKey == source.expandedKey)
            defaults.set(source == .screenshot, forKey: separate.storageKey)
        }
        let reloaded = try #require(UserDefaults(suiteName: domain))
        #expect(!Input.opening(nil, source: .selection, in: reloaded).isExpanded)
        #expect(Input.opening(nil, source: .screenshot, in: reloaded).isExpanded)
        #expect(!Input.opening(nil, in: reloaded).isExpanded)
        reloaded.set("alwaysUnfold", forKey: Input.Source.selection.policyKey)
        #expect(Input.opening(nil, source: .selection, in: reloaded).isExpanded)
        #expect(!Input.opening(.last, source: .selection, in: reloaded).isExpanded)
        #expect(!Input.opening(.alwaysFold, source: .screenshot, in: reloaded).isExpanded)
        reloaded.removeObject(forKey: Input.Source.screenshot.policyKey)
        #expect(!Input.opening(nil, source: .screenshot, in: reloaded).isExpanded)
        reloaded.set("last", forKey: Input.Source.screenshot.policyKey)
        #expect(Input.opening(nil, source: .screenshot, in: reloaded).isExpanded)
    }

    @Test func interactiveScriptsRouteInputPreferencesOnlyForSelectionAndSnips() {
        typealias Source = QuickTranslationInputPreferences.Source
        #expect(Source(action: "selectionTranslate") == .selection)
        #expect(Source(action: "snipTranslate") == .screenshot)
        for other in ["showWindow", "inputTranslate", "translateText", "translateImage", "pasteboardTranslate"] {
            #expect(Source(action: other) == nil)
        }
    }

    @Test func oneRequestCanOverrideInputFoldingWithoutSavingAChange() throws {
        let domain = "naveway.quick-input." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        #expect(QuickTranslationInputPreferences.opening(nil, in: defaults).isExpanded)
        defaults.set(false, forKey: QuickTranslationInputPreferences.expandedKey)
        defaults.set(NavewayScriptRequest.InputBoxState.last.rawValue, forKey: QuickTranslationInputPreferences.policyKey)
        #expect(!QuickTranslationInputPreferences.opening(nil, in: defaults).isExpanded)
        #expect(QuickTranslationInputPreferences.opening(.alwaysUnfold, in: defaults).isExpanded)
        #expect(!QuickTranslationInputPreferences.opening(.last, in: defaults).isExpanded)
        #expect(!QuickTranslationInputPreferences.opening(nil, in: defaults).isExpanded)
        defaults.set(NavewayScriptRequest.InputBoxState.alwaysFold.rawValue, forKey: QuickTranslationInputPreferences.policyKey)
        defaults.set(true, forKey: QuickTranslationInputPreferences.expandedKey)
        #expect(!QuickTranslationInputPreferences.opening(nil, in: defaults).isExpanded)
        #expect(QuickTranslationInputPreferences.opening(.last, in: defaults).isExpanded)
    }
}
