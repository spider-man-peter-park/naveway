import AppKit
import Testing
@testable import Naveway

struct DisplayWindowOverlayTests {
    private let scope = WindowPickerScope(
        display: CaptureDisplay(id: 55, permanentID: "outer", name: "Above",
                                frame: CGRect(x: -700, y: 900, width: 600, height: 400),
                                pixels: CGSize(width: 1200, height: 800)),
        screenBounds: CGRect(x: -700, y: -400, width: 600, height: 400))
    private let stamp = WindowPickerOwner(launch: Date(timeIntervalSince1970: 30), bundle: "fixture.browser")
    private let overlay = CaptureWindowIdentity(id: 11, owner: 9)

    private func candidate(id: CGWindowID, owner: pid_t, layer: Int = 0, frame: CGRect? = nil) -> CaptureWindowCandidate {
        CaptureWindowCandidate(identity: .init(id: id, owner: owner),
                               frame: frame ?? CGRect(x: -650, y: -350, width: 300, height: 300), layer: layer)
    }

    @Test func outlineClipsToDisplayAndUsesFlippedAppKitPointsOnRetina() {
        let window = CGRect(x: -730, y: -380, width: 220, height: 400)
        #expect(scope.globalPoint(from: CGPoint(x: 34, y: 52)) == CGPoint(x: -666, y: -348))
        #expect(scope.outline(for: window) == CGRect(x: 0, y: 20, width: 190, height: 380))
        #expect(scope.outline(for: window.offsetBy(dx: 1500, dy: 0)) == nil)
    }

    @Test func hoverOnlyChoosesTheFrontEligibleWindowAndDoesNotLookThroughOcclusion() throws {
        let point = CGPoint(x: -500, y: -280)
        let front = candidate(id: 31, owner: 40), back = candidate(id: 30, owner: 41)
        let ownPicker = candidate(id: overlay.id, owner: overlay.owner, layer: 1000)
        let ownPin = candidate(id: 12, owner: overlay.owner, layer: 8)
        let menu = candidate(id: 14, owner: 40, layer: 3)
        let recycledOverlayID = candidate(id: overlay.id, owner: 88)
        let unsupportedWindow = candidate(id: 17, owner: 90)
        let eligible = [front.identity: stamp, back.identity: stamp, menu.identity: stamp]
        func hit(_ windows: [CaptureWindowCandidate]) -> WindowPickerSelection? {
            WindowPickerSelection.hit(at: point, ignoring: overlay, in: windows, eligible: eligible, scope: scope)
        }
        #expect(hit([ownPicker, front, back])?.window == front)
        #expect(hit([ownPicker, back, front])?.window == back)
        #expect(hit([ownPicker, ownPin, front]) == nil)
        #expect(hit([ownPicker, menu, front]) == nil)
        #expect(hit([ownPicker, recycledOverlayID, front]) == nil)
        #expect(hit([ownPicker, unsupportedWindow, front]) == nil)
        #expect(WindowPickerSelection.hit(at: .zero, ignoring: overlay, in: [front], eligible: eligible, scope: scope) == nil)
    }

    @Test func confirmationRejectsWindowSwitchesAndKeepsTheFreshClickPoint() throws {
        let initial = CGPoint(x: -500, y: -280), other = CGPoint(x: -480, y: -290)
        let front = candidate(id: 31, owner: 40), back = candidate(id: 30, owner: 40)
        let eligible = [front.identity: stamp, back.identity: stamp]
        func hit(_ point: CGPoint, _ windows: [CaptureWindowCandidate]) -> WindowPickerSelection? {
            WindowPickerSelection.hit(at: point, ignoring: overlay, in: windows, eligible: eligible, scope: scope)
        }
        let shown = try #require(hit(initial, [front, back]))
        let clicked = try #require(hit(other, [front, back]))
        let swapped = try #require(hit(other, [back, front]))
        #expect(WindowPickerSelection.confirm(shown, current: clicked, pressed: shown, requiresPress: true)?.point == other)
        #expect(WindowPickerSelection.confirm(shown, current: swapped) == nil)
        #expect(WindowPickerSelection.confirm(shown, current: clicked, pressed: swapped, requiresPress: true) == nil)
        #expect(WindowPickerSelection.confirm(shown, current: nil) == nil)
        #expect(WindowPickerSelection.confirm(nil, current: clicked) == nil)
    }

    @Test func finalCheckingRejectsChangedGeometryOwnerOrNewOcclusion() throws {
        let point = CGPoint(x: -500, y: -280)
        let original = candidate(id: 31, owner: 40)
        let ownPicker = candidate(id: overlay.id, owner: overlay.owner, layer: 1000)
        let eligible = [original.identity: stamp]
        let selected = try #require(WindowPickerSelection.hit(at: point, ignoring: overlay,
                          in: [ownPicker, original], eligible: eligible, scope: scope))
        let relaunched = WindowPickerOwner(launch: stamp.launch.addingTimeInterval(5), bundle: stamp.bundle)
        let moved = candidate(id: original.identity.id, owner: original.identity.owner, frame: original.frame.offsetBy(dx: 5, dy: 0))
        let occluder = candidate(id: 41, owner: 90, layer: 4)
        #expect(selected.isCurrent(owner: stamp, windows: [ownPicker, original]))
        #expect(!selected.isCurrent(owner: relaunched, windows: [original]))
        #expect(!selected.isCurrent(owner: nil, windows: [original]))
        #expect(!selected.isCurrent(owner: stamp, windows: [moved]))
        #expect(!selected.isCurrent(owner: stamp, windows: [occluder, original]))
        #expect(!selected.isCurrent(owner: stamp, windows: []))
    }

    @Test func windowGroupKeepsExplicitMembersThroughOcclusionAndRejectsChangedMembers() throws {
        let first = candidate(id: 31, owner: 40)
        let second = candidate(id: 32, owner: 41, frame: CGRect(x: -340, y: -210, width: 210, height: 180))
        let eligible = [first.identity: stamp, second.identity: stamp]
        func select(_ window: CaptureWindowCandidate) -> WindowPickerSelection? {
            WindowPickerSelection.hit(at: CGPoint(x: window.frame.midX, y: window.frame.midY), ignoring: overlay,
                                      in: [first, second], eligible: eligible, scope: scope)
        }
        let one = try #require(select(first))
        let two = try #require(select(second))
        let occluder = candidate(id: 41, owner: 90, layer: 4)
        let moved = candidate(id: second.identity.id, owner: second.identity.owner, frame: second.frame.offsetBy(dx: 2, dy: 0))
        let relaunched = WindowPickerOwner(launch: stamp.launch.addingTimeInterval(1), bundle: stamp.bundle)
        var group = WindowPickerGroup(scope: scope)
        #expect(!group.isCurrent(in: [first, second], owner: { _ in stamp }))
        group.toggle(one)
        group.toggle(two)
        #expect(group.identities == [first.identity, second.identity])
        #expect(group.isCurrent(in: [occluder, first, second], owner: { _ in stamp }))
        #expect(!group.isCurrent(in: [first], owner: { _ in stamp }))
        #expect(!group.isCurrent(in: [first, moved], owner: { _ in stamp }))
        #expect(!group.isCurrent(in: [first, second], owner: { $0 == second.identity.owner ? relaunched : stamp }))
        group.toggle(one)
        #expect(group.identities == [second.identity])
    }

    @MainActor @Test func windowSelectionSurvivesTheModeSwitchAndReturnUsesTheEntireGroup() async throws {
        _ = NSApplication.shared
        let first = candidate(id: 31, owner: 40, frame: CGRect(x: -660, y: -330, width: 140, height: 130))
        let second = candidate(id: 32, owner: 41, frame: CGRect(x: -460, y: -290, width: 150, height: 150))
        var windows = [first, second]
        var choices: [DisplayWindowOverlay.Choice?] = []
        var modeSwitches = 0
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: scope.display.frame.size), styleMask: .borderless,
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let picker = WindowPickerView(scope: scope, eligible: [first.identity: stamp, second.identity: stamp], mode: .screenshot,
                                      visibleWindows: { windows }, switchMode: { modeSwitches += 1 },
                                      finish: { choices.append($0) })
        panel.contentView = picker
        func mouse(_ type: NSEvent.EventType, at point: CGPoint, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: picker.convert(point, to: nil), modifierFlags: flags,
                                            timestamp: 1, windowNumber: panel.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let firstPoint = CGPoint(x: 100, y: 150), secondPoint = CGPoint(x: 310, y: 190)
        picker.mouseMoved(with: try mouse(.mouseMoved, at: firstPoint))
        picker.mouseDown(with: try mouse(.leftMouseDown, at: firstPoint, flags: [.shift, .option]))
        picker.keyDown(with: try space(in: panel))
        #expect(modeSwitches == 0)
        picker.mouseUp(with: try mouse(.leftMouseUp, at: firstPoint))
        #expect(choices.isEmpty)

        try await Task.sleep(for: .milliseconds(65))
        picker.mouseMoved(with: try mouse(.mouseMoved, at: secondPoint))
        picker.mouseDown(with: try mouse(.leftMouseDown, at: secondPoint))
        let foregroundMenu = candidate(id: 33, owner: 42, layer: 4, frame: second.frame)
        windows.insert(foregroundMenu, at: 0)
        picker.mouseUp(with: try mouse(.leftMouseUp, at: secondPoint))
        #expect(choices.isEmpty)
        windows.removeFirst()
        try await Task.sleep(for: .milliseconds(65))
        picker.mouseMoved(with: try mouse(.mouseMoved, at: secondPoint))
        picker.mouseDown(with: try mouse(.leftMouseDown, at: secondPoint))
        picker.mouseUp(with: try mouse(.leftMouseUp, at: secondPoint))
        #expect(choices.isEmpty)

        picker.keyDown(with: try space(in: panel, repeats: true))
        #expect(modeSwitches == 0)
        picker.keyDown(with: try space(in: panel))
        #expect(modeSwitches == 1 && choices.isEmpty)

        let restored = WindowPickerView(scope: scope, eligible: [first.identity: stamp, second.identity: stamp], mode: .screenshot,
                                        visibleWindows: { windows }, group: picker.group, finish: { choices.append($0) })
        panel.contentView = restored
        let confirm = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 2, windowNumber: panel.windowNumber, context: nil,
                                                   characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        restored.keyDown(with: confirm)
        #expect(choices.count == 1)
        if case .group(let group) = choices.first.flatMap({ $0 }) {
            #expect(group.identities == [first.identity, second.identity])
        } else { Issue.record("Return did not confirm the selected window group") }
    }

    @MainActor @Test func aMovedWindowKeepsThePickerOpenForAnotherConfirmation() throws {
        _ = NSApplication.shared
        let first = candidate(id: 31, owner: 40)
        let second = candidate(id: 32, owner: 41, frame: CGRect(x: -340, y: -210, width: 210, height: 180))
        let moved = candidate(id: 32, owner: 41, frame: second.frame.offsetBy(dx: 30, dy: 5))
        let selected = WindowPickerGroup(scope: scope, selections: [first, second].map { .init(window: $0, owner: stamp) })
        let panel = testPanel()
        defer { panel.close() }
        var choices: [DisplayWindowOverlay.Choice?] = []
        let picker = WindowPickerView(scope: scope, eligible: [first.identity: stamp, second.identity: stamp], mode: .screenshot,
                                      visibleWindows: { [first, moved] }, group: selected) { choices.append($0) }
        panel.contentView = picker
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))

        picker.keyDown(with: enter)
        #expect(choices.isEmpty)
        #expect(picker.group.identities == [first.identity])
        #expect(picker.accessibilityLabel()?.contains(NavewayPreferences.shared.text(
            "Some selected windows changed. Review the selection before capturing.")) == true)

        picker.keyDown(with: enter)
        #expect(choices == [.group(picker.group)])
    }

    @Test func captureHintsStartEnabledAndFollowTheSavedSelectionPreference() throws {
        let suite = "naveway.tests.hints.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(CaptureRegionSettings(defaults: defaults).showsHints)
        defaults.set(false, forKey: CaptureRegionSettings.hintsKey)
        #expect(!CaptureRegionSettings(defaults: defaults).showsHints)
        defaults.set(true, forKey: CaptureRegionSettings.hintsKey)
        #expect(CaptureRegionSettings(defaults: defaults).showsHints)
        defaults.set("invalid", forKey: CaptureRegionSettings.hintsKey)
        #expect(CaptureRegionSettings(defaults: defaults).showsHints)
    }

    @MainActor @Test func hiddenRegionHintsKeepAccessibilityWarningsAndMeasurementTools() {
        _ = NSApplication.shared
        func picker(_ mode: DisplayRegionOverlay.Mode, hints: Bool = false) -> RegionOverlayView {
            RegionOverlayView(display: scope.display, mode: mode, outline: RegionSelectionOutline(),
                              switchMode: {}, showsHints: hints) { _ in }
        }
        for mode in [DisplayRegionOverlay.Mode.drag, .ratio(.wide), .fixed(600, 400)] {
            let visible = picker(mode, hints: true), hidden = picker(mode)
            #expect(visible.showsInstructions && !hidden.showsInstructions)
            #expect(hidden.accessibilityLabel() == visible.accessibilityLabel())
            #expect(hidden.accessibilityLabel()?.contains(NavewayPreferences.shared.text("Space to select a window")) == true)
        }
        #expect(picker(.fixed(1201, 400)).showsInstructions)
        #expect(picker(.ruler).showsInstructions)
        #expect(picker(.adjustScroll(initial: CGRect(x: 20, y: 30, width: 200, height: 100), direction: nil)).showsInstructions)
    }

    @MainActor @Test func hiddenWindowHintsKeepTheOptionWarningAndSeparateToolInstructions() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        let target = candidate(id: 31, owner: 40)
        func picker(_ mode: DisplayWindowOverlay.Mode, hints: Bool = false) -> WindowPickerView {
            let view = WindowPickerView(scope: scope, eligible: [target.identity: stamp], mode: mode,
                                        visibleWindows: { [target] }, showsHints: hints) { _ in }
            panel.contentView = view
            return view
        }
        for mode in [DisplayWindowOverlay.Mode.single, .regionOrWindow] {
            let tool = picker(mode)
            #expect(visibleMessages(tool).contains(tool.accessibilityLabel() ?? ""))
        }
        let shown = picker(.screenshot, hints: true)
        let plain = try #require(shown.accessibilityLabel())
        #expect(visibleMessages(shown).contains(plain))
        let hidden = picker(.screenshot)
        #expect(hidden.accessibilityLabel() == plain)
        #expect(visibleMessages(hidden).isEmpty)
        let point = CGPoint(x: 80, y: 120)
        hidden.mouseMoved(with: try mouse(.mouseMoved, at: point, in: hidden, flags: .option))
        let warning = NavewayPreferences.shared.text("Click or press Return to capture the screen area, including overlapping content · Esc to cancel")
        #expect(visibleMessages(hidden) == [warning])
        hidden.mouseMoved(with: try mouse(.mouseMoved, at: point, in: hidden))
        #expect(visibleMessages(hidden).isEmpty)
    }

    @MainActor @Test func hiddenWindowHintsKeepTheCountAndRequireReviewOfChangedWindows() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        let first = candidate(id: 31, owner: 40), second = candidate(id: 32, owner: 41)
        let group = WindowPickerGroup(scope: scope, selections: [first, second].map { .init(window: $0, owner: stamp) })
        var chosen: [DisplayWindowOverlay.Choice?] = []
        let picker = WindowPickerView(scope: scope, eligible: [first.identity: stamp, second.identity: stamp],
                                      mode: .multiple, visibleWindows: { [first] }, group: group, showsHints: false) {
            chosen.append($0)
        }
        panel.contentView = picker
        let prefs = NavewayPreferences.shared
        let format = prefs.text("%lld selected")
        #expect(visibleMessages(picker) == [String(format: format, locale: prefs.locale, 2)])
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        picker.keyDown(with: enter)
        #expect(chosen.isEmpty)
        #expect(visibleMessages(picker).contains(prefs.text("Some selected windows changed. Review the selection before capturing.")))
        #expect(visibleMessages(picker).contains(String(format: format, locale: prefs.locale, 1)))
        picker.keyDown(with: enter)
        #expect(chosen == [.group(picker.group)] && picker.group.identities == [first.identity])
    }

    @MainActor private func visibleMessages(_ view: NSView) -> [String] {
        if view.isHidden { return [] }
        if let field = view as? NSTextField { return [field.stringValue] }
        return view.subviews.flatMap { visibleMessages($0) }
    }

    @MainActor @Test func windowActionsUseLightTextOnTheDarkOverlayInBothSystemAppearances() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            let picker = WindowPickerView(scope: scope, eligible: [:], mode: .screenshot, showsHints: false) { _ in }
            panel.contentView = picker
            let actions = try #require(picker.subviews.compactMap { $0 as? NSStackView }.first)
            let buttons = try #require(actions.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
            #expect(buttons.arrangedSubviews.count == 2)
            for button in buttons.arrangedSubviews {
                #expect(button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            }
        }
    }

    @MainActor @Test func nativeListKeepsPreselectedRowsAndRequiresAnExplicitSelection() throws {
        _ = NSApplication.shared
        let picker = CaptureWindowList(titles: ["Document", "Preview", "Document"], title: "Fixture",
                                       multiple: true, preselected: IndexSet([0, 2, 90]))
        let capture = try #require(picker.alert.buttons.first)
        #expect(picker.table.allowsMultipleSelection)
        #expect(picker.table.selectedRowIndexes == IndexSet([0, 2]))
        #expect(picker.alert.window.initialFirstResponder === picker.table)
        #expect(capture.isEnabled)

        picker.table.deselectAll(nil)
        #expect(!capture.isEnabled)
        picker.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(capture.isEnabled)
        #expect(!CaptureWindowList(titles: ["Single"], title: "Fixture").table.allowsMultipleSelection)
    }

    @MainActor @Test func singleWindowPickerOpensTheListWithUnmodifiedSpace() throws {
        _ = NSApplication.shared
        let target = candidate(id: 31, owner: 40)
        let panel = testPanel()
        defer { panel.close() }
        var choices: [DisplayWindowOverlay.Choice?] = []
        let picker = WindowPickerView(scope: scope, eligible: [target.identity: stamp], mode: .single,
                                      visibleWindows: { [target] }, finish: { choices.append($0) })
        panel.contentView = picker
        let point = CGPoint(x: 103, y: 107)
        picker.mouseMoved(with: try mouse(.mouseMoved, at: point, in: picker))

        picker.keyDown(with: try space(in: panel, modifiers: .option))
        picker.keyDown(with: try space(in: panel, repeats: true))
        #expect(choices.isEmpty)

        picker.keyDown(with: try space(in: panel))
        #expect(choices == [.list(nil)])

        picker.mouseDown(with: try mouse(.leftMouseDown, at: point, in: picker))
        picker.keyDown(with: try space(in: panel))
        #expect(choices == [.list(nil)])
        picker.mouseUp(with: try mouse(.leftMouseUp, at: point, in: picker))
        if case .window(let selection)? = choices.last.flatMap({ $0 }) {
            #expect(selection.window == target)
        } else {
            Issue.record("The pointer click should still select the highlighted window.")
        }
    }

    @MainActor @Test func regionShortcutLeavesARetinaDragInProgressAndIgnoresModifiedSpace() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        var switches = 0
        var regions: [CGRect?] = []
        let picker = RegionOverlayView(display: scope.display, mode: .ratio(.square), outline: RegionSelectionOutline(),
                                        switchMode: { switches += 1 }, finish: { regions.append($0) })
        panel.contentView = picker

        let initial = try space(in: panel)
        #expect(DisplayWindowOverlay.isModeSwitch(initial))
        for modifier: NSEvent.ModifierFlags in [.shift, .control, .option, .command, .function] {
            #expect(try !DisplayWindowOverlay.isModeSwitch(space(in: panel, modifiers: modifier)))
        }
        picker.keyDown(with: try space(in: panel, repeats: true))
        #expect(switches == 0)
        picker.keyDown(with: initial)
        #expect(switches == 1 && regions.isEmpty)
        let from = CGPoint(x: 20, y: 30), to = CGPoint(x: 140, y: 70)
        picker.mouseDown(with: try mouse(.leftMouseDown, at: from, in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: to, in: picker))
        picker.keyDown(with: initial)
        #expect(switches == 1 && regions.isEmpty)
        picker.mouseUp(with: try mouse(.leftMouseUp, at: to, in: picker))
        #expect(regions == [CGRect(x: 40, y: 60, width: 80, height: 80)])
    }

    @MainActor @Test func regionPickerIgnoresStrayReleasesAndUnconfirmedKeyboardSelections() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        func confirm(_ code: UInt16, repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                          windowNumber: panel.windowNumber, context: nil, characters: "\r",
                                          charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: code))
        }
        let from = CGPoint(x: 20, y: 30), to = CGPoint(x: 140, y: 70)
        for mode: DisplayRegionOverlay.Mode in [.drag, .ratio(.square), .fixed(128, 96)] {
            var results: [CGRect?] = []
            let picker = RegionOverlayView(display: scope.display, mode: mode, outline: .init()) { results.append($0) }
            panel.contentView = picker
            picker.keyDown(with: try confirm(36))
            picker.mouseUp(with: try mouse(.leftMouseUp, at: from, in: picker))
            #expect(results.isEmpty)
            picker.mouseDown(with: try mouse(.leftMouseDown, at: from, in: picker))
            picker.keyDown(with: try confirm(76))
            picker.mouseDragged(with: try mouse(.leftMouseDragged, at: to, in: picker))
            picker.keyDown(with: try confirm(36, repeated: true))
            #expect(results.isEmpty)
            picker.mouseUp(with: try mouse(.leftMouseUp, at: to, in: picker))
            picker.mouseUp(with: try mouse(.leftMouseUp, at: to, in: picker))
            #expect(results.count == 1 && results.first.flatMap { $0 }?.isEmpty == false)
        }
    }

    @MainActor @Test func fixedRegionCanStillBeConfirmedFromTheKeyboardAfterHovering() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        let point = CGPoint(x: 120, y: 65)
        var results: [CGRect?] = []
        let picker = RegionOverlayView(display: scope.display, mode: .fixed(128, 96), outline: .init()) { results.append($0) }
        panel.contentView = picker
        picker.mouseMoved(with: try mouse(.mouseMoved, at: point, in: picker))
        for repeated in [true, false] {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                                     windowNumber: panel.windowNumber, context: nil, characters: "\r",
                                                     charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 76))
            picker.keyDown(with: key)
        }
        #expect(try results == [scope.display.fixed(at: point, width: 128, height: 96)])
    }

    @MainActor @Test func pinShortcutWaitsForARegionThenConfirmsTheCurrentRetinaDrag() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        let inbox = CaptureShortcutInbox()
        let pin = try #require(inbox.beginScreenshot(shortcut: "⌘⇧P"))
        var regions: [CGRect?] = []
        let picker = RegionOverlayView(display: scope.display, mode: .ratio(.square),
                                       outline: RegionSelectionOutline(), pin: pin) { rect in
            regions.append(rect)
            pin.confirmSelection = nil
        }
        defer { pin.confirmSelection = nil }
        panel.contentView = picker
        pin.confirmSelection = picker.confirmSelectionForPin
        #expect(inbox.pinScreenshot() && pin.requested && regions.isEmpty)
        picker.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 20, y: 30), in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 140, y: 70), in: picker))
        #expect(inbox.pinScreenshot())
        #expect(regions == [CGRect(x: 40, y: 60, width: 80, height: 80)])
        #expect(inbox.pinScreenshot() && regions.count == 1)
    }

    @MainActor @Test func pinShortcutRevalidatesTheHighlightedWindowAndConfirmsAnExplicitGroup() throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        let inbox = CaptureShortcutInbox()
        let pin = try #require(inbox.beginScreenshot(shortcut: "⌥⌃P"))
        let first = candidate(id: 31, owner: 40)
        let second = candidate(id: 32, owner: 41, frame: CGRect(x: -340, y: -210, width: 210, height: 180))
        let occluder = candidate(id: 33, owner: 42, layer: 4, frame: first.frame)
        let eligible = [first.identity: stamp, second.identity: stamp]
        var windows = [first, second]
        var chosen: [DisplayWindowOverlay.Choice?] = []
        let picker = WindowPickerView(scope: scope, eligible: eligible, mode: .screenshot,
                                      visibleWindows: { windows }, pin: pin) { chosen.append($0) }
        panel.contentView = picker
        let point = CGPoint(x: 100, y: 150)
        let hovered = try mouse(.mouseMoved, at: point, in: picker)
        picker.mouseMoved(with: hovered)
        pin.confirmSelection = { picker.confirmSelectionForPin(at: hovered.locationInWindow) }
        defer { pin.confirmSelection = nil }

        windows.insert(occluder, at: 0)
        #expect(inbox.pinScreenshot() && chosen.isEmpty)
        windows.removeFirst()
        #expect(inbox.pinScreenshot() && chosen.isEmpty)
        #expect(inbox.pinScreenshot())
        guard case .window(let window) = try #require(chosen.last) else {
            Issue.record("Expected the revalidated window")
            return
        }
        #expect(window.window == first)

        var group = WindowPickerGroup(scope: scope)
        group.toggle(window)
        let other = try #require(WindowPickerSelection.hit(at: CGPoint(x: second.frame.midX, y: second.frame.midY),
            ignoring: overlay, in: windows, eligible: eligible, scope: scope))
        group.toggle(other)
        let multiple = WindowPickerView(scope: scope, eligible: eligible, mode: .multiple,
                                        visibleWindows: { windows }, group: group, pin: pin) { chosen.append($0) }
        panel.contentView = multiple
        pin.confirmSelection = { multiple.confirmSelectionForPin(at: .zero) }
        #expect(inbox.pinScreenshot())
        #expect(chosen.count == 2 && chosen.last == .some(.group(group)))
    }

    @MainActor @Test func optionClickAndReturnChooseTheVisibleRegionOnThePickerDisplay() throws {
        _ = NSApplication.shared
        let target = candidate(id: 31, owner: 40, frame: CGRect(x: -725, y: -390, width: 260, height: 190))
        let menu = candidate(id: 32, owner: 41, layer: 4, frame: target.frame)
        var windows = [target]
        var choices: [DisplayWindowOverlay.Choice?] = []
        let panel = PointerPanel(contentRect: CGRect(origin: .zero, size: scope.display.frame.size), styleMask: .borderless,
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let picker = WindowPickerView(scope: scope, eligible: [target.identity: stamp], mode: .screenshot,
                                      visibleWindows: { windows }, finish: { choices.append($0) })
        panel.contentView = picker
        let point = CGPoint(x: 60, y: 80)
        panel.pointer = picker.convert(point, to: nil)
        let expected = CGRect(x: 0, y: 20, width: 470, height: 380)
        let holdHint = NavewayPreferences.shared.text("Hold Option for the window's screen area")
        let captureHint = NavewayPreferences.shared.text("Click or press Return to capture the screen area, including overlapping content · Esc to cancel")
        #expect(picker.accessibilityLabel()?.contains(holdHint) == true)

        picker.mouseMoved(with: try mouse(.mouseMoved, at: point, in: picker))
        picker.mouseDown(with: try mouse(.leftMouseDown, at: point, in: picker))
        picker.mouseUp(with: try mouse(.leftMouseUp, at: point, in: picker))
        guard case .window(let selected)? = choices.last.flatMap({ $0 }) else {
            Issue.record("The plain click did not select the isolated window")
            return
        }
        #expect(selected.window == target)

        picker.mouseDown(with: try mouse(.leftMouseDown, at: point, in: picker, flags: .option))
        #expect(picker.accessibilityLabel()?.contains(captureHint) == true)
        picker.mouseUp(with: try mouse(.leftMouseUp, at: point, in: picker))
        #expect(choices.last == .some(.windowRegion(selected)))
        #expect(try selected.visibleRegion() == expected)
        #expect(picker.accessibilityLabel()?.contains(holdHint) == true)

        let optionReturn = try #require(NSEvent.keyEvent(with: .keyDown, location: panel.pointer, modifierFlags: .option,
                                                        timestamp: 2, windowNumber: panel.windowNumber, context: nil,
                                                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        picker.keyDown(with: optionReturn)
        #expect(choices.count == 3 && choices.last == .some(.windowRegion(selected)))

        picker.mouseDown(with: try mouse(.leftMouseDown, at: point, in: picker, flags: .option))
        windows = [menu, target]
        picker.mouseUp(with: try mouse(.leftMouseUp, at: point, in: picker, flags: .option))
        #expect(choices.count == 3)
    }

    @MainActor @Test func visibleRegionChecksWindowGeometryOnBothSidesOfTheFrameRead() async throws {
        let target = candidate(id: 31, owner: 40, frame: CGRect(x: -715, y: -360, width: 150, height: 130))
        let moved = candidate(id: 31, owner: 40, frame: target.frame.offsetBy(dx: 12, dy: 0))
        var visible = [target]
        let selected = try #require(WindowPickerSelection.hit(at: CGPoint(x: -650, y: -290), ignoring: overlay,
                                                               in: visible, eligible: [target.identity: stamp], scope: scope))
        let bounds = CGRect(x: 0, y: 80, width: 270, height: 260)
        let verify = {
            guard selected.isCurrent(owner: stamp, windows: visible) else { throw RecordingSourceError.windowUnavailable }
        }
        let context = try #require(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let displayRaster = try #require(context.makeImage())
        let result = try await selected.captureVisibleRegion(verify: verify) { rect in
            #expect(rect == bounds)
            return try #require(displayRaster.cropping(to: rect))
        }
        #expect(result.bounds == bounds && result.image.width == 270 && result.image.height == 260)
        await #expect(throws: DisplayCaptureError.changed) {
            _ = try await selected.captureVisibleRegion(verify: verify) { _ in displayRaster }
        }
        await #expect(throws: RecordingSourceError.windowUnavailable) {
            _ = try await selected.captureVisibleRegion(verify: verify) { _ in
                visible = [moved]
                return result.image
            }
        }
        await #expect(throws: RecordingSourceError.windowUnavailable) {
            _ = try await selected.captureVisibleRegion(verify: verify) { _ in
                Issue.record("A stale window reached capture")
                return result.image
            }
        }
    }

    @MainActor @Test func combinedPickerClicksAnIsolatedWindowAndDragsInTheStartingDisplaysPixels() throws {
        _ = NSApplication.shared
        let front = candidate(id: 31, owner: 40)
        var choices: [DisplayWindowOverlay.Choice?] = []
        var highlights: [CaptureWindowCandidate?] = []
        let panel = testPanel()
        defer { panel.close() }
        let picker = WindowPickerView(scope: scope, eligible: [front.identity: stamp], mode: .regionOrWindow,
                                      visibleWindows: { [front] }, finish: { choices.append($0) })
        picker.onHighlightedWindow = { highlights.append($0) }
        panel.contentView = picker
        let start = CGPoint(x: 103, y: 107)
        picker.mouseMoved(with: try mouse(.mouseMoved, at: start, in: picker))
        #expect(highlights == [front])
        picker.mouseDown(with: try mouse(.leftMouseDown, at: start, in: picker))
        picker.mouseUp(with: try mouse(.leftMouseUp, at: start, in: picker))
        #expect(choices.count == 1)
        if case .window(let selection)? = choices.first.flatMap({ $0 }) {
            #expect(selection.window == front && selection.scope == scope)
        } else { Issue.record("Click did not confirm the highlighted window") }

        picker.mouseDown(with: try mouse(.leftMouseDown, at: start, in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 300, y: 200), in: picker))
        #expect(highlights.last == .some(nil))
        #expect(choices.count == 1)
        picker.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 650, y: 450), in: picker))
        #expect(choices.last == .some(.region(scope: scope, pixels: CGRect(x: 206, y: 214, width: 994, height: 586))))
    }

    @MainActor @Test func combinedPickerRejectsAnOccludedClickAndStillAcceptsAnAreaWithNoWindows() throws {
        _ = NSApplication.shared
        let front = candidate(id: 31, owner: 40)
        let menu = candidate(id: 32, owner: 41, layer: 4)
        var windows = [front]
        var choices: [DisplayWindowOverlay.Choice?] = []
        let panel = testPanel()
        defer { panel.close() }
        let picker = WindowPickerView(scope: scope, eligible: [front.identity: stamp], mode: .regionOrWindow,
                                      visibleWindows: { windows }, finish: { choices.append($0) })
        panel.contentView = picker
        let start = CGPoint(x: 100, y: 100)
        let end = CGPoint(x: 130, y: 180)
        picker.mouseMoved(with: try mouse(.mouseMoved, at: start, in: picker))
        picker.mouseDown(with: try mouse(.leftMouseDown, at: start, in: picker))
        windows = [menu, front]
        picker.mouseUp(with: try mouse(.leftMouseUp, at: start, in: picker))
        #expect(choices.isEmpty)

        windows = []
        picker.mouseDown(with: try mouse(.leftMouseDown, at: start, in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: picker))
        picker.mouseUp(with: try mouse(.leftMouseUp, at: start, in: picker))
        #expect(choices.isEmpty)

        picker.mouseDown(with: try mouse(.leftMouseDown, at: start, in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: picker))
        picker.mouseUp(with: try mouse(.leftMouseUp, at: end, in: picker))
        #expect(choices == [.region(scope: scope, pixels: CGRect(x: 200, y: 200, width: 60, height: 160))])

        picker.cancelOperation(nil)
        #expect(choices.last == .some(nil))
    }

    @MainActor @Test func stoppedPointerHighlightsLastWindowAndAcceptsTheFirstOptionClick() async throws {
        _ = NSApplication.shared
        let first = candidate(id: 31, owner: 40)
        let last = candidate(id: 32, owner: 41, frame: first.frame.offsetBy(dx: 310, dy: 0))
        let panel = testPanel()
        defer { panel.close() }
        var changes: [CaptureWindowCandidate?] = []
        var choices: [DisplayWindowOverlay.Choice?] = []
        let picker = WindowPickerView(scope: scope, eligible: [first.identity: stamp, last.identity: stamp],
                                      mode: .screenshot, visibleWindows: { [last, first] }, finish: { choices.append($0) })
        panel.contentView = picker
        picker.onHighlightedWindow = { changes.append($0) }
        let end = CGPoint(x: 451, y: 107)
        for point in [CGPoint(x: 103, y: 107), CGPoint(x: 351, y: 107), end] {
            picker.mouseMoved(with: try mouse(.mouseMoved, at: point, in: picker, flags: .option))
        }
        try await waitForHighlight { changes.last.flatMap { $0 } == last }
        #expect(changes.last.flatMap { $0 } == last)
        picker.mouseDown(with: try mouse(.leftMouseDown, at: end, in: picker, flags: .option))
        picker.mouseUp(with: try mouse(.leftMouseUp, at: end, in: picker, flags: .option))
        guard case .windowRegion(let selected)? = choices.first.flatMap({ $0 }) else {
            Issue.record("The initial Option-click on the final highlighted window must select its region.")
            return
        }
        #expect(choices.count == 1 && selected.window == last)
    }

    @MainActor @Test func trailingHoverRechecksOcclusionEvenIfThePointerStops() async throws {
        _ = NSApplication.shared
        let target = candidate(id: 31, owner: 40)
        let cover = candidate(id: 32, owner: 41, layer: 3)
        let panel = testPanel()
        defer { panel.close() }
        var windows = [target]
        var changes: [CaptureWindowCandidate?] = []
        let picker = WindowPickerView(scope: scope, eligible: [target.identity: stamp], mode: .single,
                                      visibleWindows: { windows }, finish: { _ in Issue.record("Unexpected capture") })
        panel.contentView = picker
        picker.onHighlightedWindow = { changes.append($0) }
        picker.mouseMoved(with: try mouse(.mouseMoved, at: CGPoint(x: 103, y: 107), in: picker))
        windows.insert(cover, at: 0)
        picker.mouseMoved(with: try mouse(.mouseMoved, at: CGPoint(x: 109, y: 107), in: picker))
        try await waitForHighlight { changes.count >= 2 }
        #expect(changes == [target, nil])
    }

    @MainActor private func waitForHighlight(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor @Test func leavingThePickerOrHandingOffToAnotherDisplayCancelsPendingHover() async throws {
        _ = NSApplication.shared
        let target = candidate(id: 31, owner: 40)
        let peer = candidate(id: 32, owner: 41)
        for action in ["exit", "handoff", "detach"] {
            let panel = testPanel()
            defer { panel.close() }
            var samples = 0
            let picker = WindowPickerView(scope: scope, eligible: [target.identity: stamp], mode: .single,
                                          visibleWindows: { samples += 1; return [target] }, finish: { _ in })
            panel.contentView = picker
            let event = try mouse(.mouseMoved, at: CGPoint(x: 103, y: 107), in: picker)
            picker.mouseMoved(with: event)
            picker.mouseMoved(with: event)
            switch action {
            case "exit": picker.mouseExited(with: event)
            case "handoff": picker.showWindowOnAnotherDisplay(peer)
            default: panel.contentView = nil
            }
            let previous = samples
            try await Task.sleep(for: .milliseconds(120))
            #expect(samples == previous)
        }
    }

    @MainActor @Test func dragAndMouseDownInvalidatePendingWindowLookups() async throws {
        _ = NSApplication.shared
        let panel = testPanel()
        defer { panel.close() }
        let target = candidate(id: 31, owner: 40)
        var samples = 0
        var changes: [CaptureWindowCandidate?] = []
        let picker = WindowPickerView(scope: scope, eligible: [target.identity: stamp], mode: .regionOrWindow,
                                      visibleWindows: { samples += 1; return [target] }, finish: { _ in })
        panel.contentView = picker
        picker.onHighlightedWindow = { changes.append($0) }
        let point = CGPoint(x: 103, y: 107)
        picker.mouseMoved(with: try mouse(.mouseMoved, at: point, in: picker))
        picker.mouseMoved(with: try mouse(.mouseMoved, at: point, in: picker))
        picker.mouseDown(with: try mouse(.leftMouseDown, at: point, in: picker))
        let held = samples
        try await Task.sleep(for: .milliseconds(120))
        #expect(samples == held)
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: point, in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: point, in: picker))
        picker.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 127, y: 140), in: picker))
        let dragged = samples
        try await Task.sleep(for: .milliseconds(120))
        #expect(samples == dragged && changes == [target, nil])
    }

    @MainActor private func testPanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: scope.display.frame.size), styleMask: .borderless,
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        return panel
    }

    @MainActor private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in picker: NSView,
                                  flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let panel = try #require(picker.window)
        return try #require(NSEvent.mouseEvent(with: type, location: picker.convert(point, to: nil), modifierFlags: flags,
                                               timestamp: 1, windowNumber: panel.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: 1))
    }

    @MainActor private func space(in panel: NSPanel, modifiers: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1,
                                      windowNumber: panel.windowNumber, context: nil, characters: " ",
                                      charactersIgnoringModifiers: " ", isARepeat: repeats, keyCode: 49))
    }
}

private final class PointerPanel: NSPanel {
    var pointer = NSPoint.zero
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}
