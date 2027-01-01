import AppKit
import Testing
@testable import Naveway

struct CaptureWindowFocusTests {
    private func window(_ id: CGWindowID, owner: pid_t, rect: CGRect, layer: Int = 0) -> CaptureWindowCandidate {
        CaptureWindowCandidate(identity: .init(id: id, owner: owner), frame: rect, layer: layer)
    }

    @Test func focusedWindowUsesFrontmostApplicationZOrderAndExcludesUtilityAndOwnWindows() {
        let rect = CGRect(x: -850, y: -720, width: 540, height: 480)
        let utility = window(1, owner: 70, rect: rect, layer: 8)
        let own = window(2, owner: 500, rect: rect)
        let other = window(3, owner: 18, rect: rect)
        let selected = window(5, owner: 70, rect: rect)
        let behind = window(4, owner: 70, rect: rect)
        let list = [utility, own, other, selected, behind]
        #expect(CaptureWindowCandidate.frontWindow(of: 70, ownPID: 500, in: list) == selected)
        #expect(CaptureWindowCandidate.frontWindow(of: 500, ownPID: 500, in: list) == nil)
        #expect(CaptureWindowCandidate.frontWindow(of: 27, ownPID: 500, in: list) == nil)
        #expect(CaptureWindowCandidate.frontWindow(of: nil, ownPID: 500, in: list) == nil)
    }

    @Test func focusedWindowPinsTheLargestVisibleDisplayInCGCoordinates() {
        let displays: [(CGDirectDisplayID, CGRect)] = [
            (7, CGRect(x: -600, y: 0, width: 600, height: 400)),
            (2, CGRect(x: 0, y: 0, width: 900, height: 600)),
            (3, CGRect(x: 0, y: -450, width: 900, height: 450))
        ]
        #expect(FocusedCaptureWindow.displayCovering(CGRect(x: -250, y: 40, width: 300, height: 200), displays: displays) == 7)
        #expect(FocusedCaptureWindow.displayCovering(CGRect(x: 0, y: -300, width: 430, height: 460), displays: displays) == 3)
        #expect(FocusedCaptureWindow.displayCovering(CGRect(x: -100, y: 10, width: 200, height: 150), displays: displays) == 2)
        #expect(FocusedCaptureWindow.displayCovering(CGRect(x: 1700, y: 10, width: 200, height: 150), displays: displays) == nil)
    }

    @Test func keyboardCaptureWaitsForOriginalWindowAndRejectsOverlapAndReplacement() throws {
        let crop = CGRect(x: -220, y: -135, width: 450, height: 220)
        let original = window(30, owner: 70, rect: crop.insetBy(dx: -50, dy: -50))
        let ownControls = window(99, owner: 800, rect: crop, layer: 8)
        let target = try #require(ScrollCaptureTarget(region: crop, ownPID: 800, candidates: [ownControls, original]))
        #expect(!target.canSample(frontmostPID: 800, candidates: [ownControls, original]))
        #expect(target.canSample(frontmostPID: 70, candidates: [ownControls, original]))
        let otherSameApp = window(40, owner: 70, rect: crop.offsetBy(dx: 500, dy: 0))
        #expect(!target.canSample(frontmostPID: 70, candidates: [otherSameApp, original]))
        let replacement = window(30, owner: 71, rect: original.frame)
        #expect(!target.canSample(frontmostPID: 70, candidates: [replacement]))
        let partlyOver = window(18, owner: 71, rect: crop.offsetBy(dx: 425, dy: 0), layer: 2)
        #expect(ScrollCaptureTarget(region: crop, ownPID: 800, candidates: [partlyOver, original]) == nil)
        #expect(!target.canSample(frontmostPID: 70, candidates: [partlyOver, original]))
        let resized = window(30, owner: 70, rect: original.frame.insetBy(dx: -10, dy: -10))
        #expect(!target.canSample(frontmostPID: 70, candidates: [resized]))
        #expect(target.canSample(frontmostPID: 70, candidates: [original, partlyOver]))
    }

    @MainActor @Test func automaticCaptureRejectsAnObstructionBeforeReadingEvenWhenTheCenterIsClear() async throws {
        let crop = CGRect(x: -740, y: 17, width: 380, height: 300)
        let source = window(12, owner: 70, rect: crop.insetBy(dx: -40, dy: -40))
        let target = try #require(ScrollCaptureTarget(region: crop, ownPID: 800, candidates: [source]))
        #expect(target.automaticTarget == AutomaticScrollPlan.Target(window: 12, pid: 70))
        let overlay = window(11, owner: 77, rect: crop.offsetBy(dx: 379, dy: 0), layer: 8)
        var reads = 0
        let result = await target.sampleIfCurrent(frontmostPID: { 70 }, windows: { [overlay, source] }) {
            reads += 1
            return 1
        }
        #expect(reads == 0 && result == nil)
    }

    @MainActor @Test func cancelledAutomaticCaptureDoesNotReadOrDeliverANewFrame() async throws {
        let crop = CGRect(x: 40, y: 30, width: 460, height: 320)
        let source = window(50, owner: 20, rect: crop)
        let target = try #require(ScrollCaptureTarget(region: crop, ownPID: 800, candidates: [source]))
        for alreadyCancelled in [true, false] {
            var reads = 0
            let work = Task { @MainActor in
                await target.sampleIfCurrent(frontmostPID: { 20 }, windows: { [source] }) {
                    reads += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 1
                }
            }
            if alreadyCancelled { work.cancel() }
            #expect(await work.value == nil)
            #expect(reads == (alreadyCancelled ? 0 : 1))
        }
    }

    @MainActor @Test func sourceChangeDuringAReadDiscardsTheFrameAndReturningCanResume() async throws {
        let crop = CGRect(x: 40, y: 30, width: 460, height: 320)
        let source = window(50, owner: 20, rect: crop)
        let target = try #require(ScrollCaptureTarget(region: crop, ownPID: 800, candidates: [source]))
        var visible = [source]
        var front: pid_t? = 20
        let replaced = await target.sampleIfCurrent(frontmostPID: { front }, windows: { visible }) {
            visible = [window(51, owner: 20, rect: crop), source]
            return 1
        }
        #expect(replaced == nil)
        visible = [source]
        let background = await target.sampleIfCurrent(frontmostPID: { front }, windows: { visible }) {
            front = 33
            return 2
        }
        #expect(background == nil)
        front = 20
        let restored = await target.sampleIfCurrent(frontmostPID: { front }, windows: { visible }) { 3 }
        #expect(restored == 3)
    }

    @MainActor private final class WorkspaceWindow: NSWindow {
        var visibleForTest = true
        var hidden = 0
        var restored = 0
        override var isVisible: Bool { visibleForTest }
        override func orderOut(_ sender: Any?) { hidden += 1; visibleForTest = false }
        override func makeKeyAndOrderFront(_ sender: Any?) { restored += 1; visibleForTest = true }
    }

    @MainActor @Test func scrollHidesAndRestoresOnlyItsOwnWorkspaceEvenWithoutKeyboardFocus() async throws {
        _ = NSApplication.shared
        let owner = WorkspaceWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        var activations = 0
        let workspace = LiveScrollWorkspace { activations += 1 }
        workspace.anchor = owner.contentView
        #expect(!owner.isKeyWindow)
        _ = try await workspace.capture {
            #expect(owner.hidden == 1 && !owner.isVisible)
            return .cancelled
        }
        #expect(owner.restored == 1 && owner.isVisible && activations == 1)
        await #expect(throws: CancellationError.self) {
            _ = try await workspace.capture { throw CancellationError() }
        }
        #expect(owner.restored == 2 && owner.isVisible && activations == 2)
    }

    @MainActor @Test func missingOrMovedScrollWorkspaceCannotStartOrReopenAnotherWindow() async throws {
        _ = NSApplication.shared
        let owner = WorkspaceWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let other = WorkspaceWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let workspace = LiveScrollWorkspace { Issue.record("Do not activate a different window") }
        _ = try await workspace.capture { Issue.record("No anchor"); return .cancelled }
        workspace.anchor = owner.contentView
        _ = try await workspace.capture {
            workspace.anchor = other.contentView
            return .cancelled
        }
        #expect(owner.hidden == 1 && owner.restored == 0)
        #expect(other.hidden == 0 && other.restored == 0)
    }

    @MainActor @Test func returningToTheScrollWorkspaceDoesNotActivateOrRestoreItTwice() async throws {
        _ = NSApplication.shared
        let owner = WorkspaceWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let workspace = LiveScrollWorkspace { Issue.record("Avoid stealing focus again") }
        workspace.anchor = owner.contentView
        _ = try await workspace.capture {
            owner.visibleForTest = true
            return .cancelled
        }
        #expect(owner.hidden == 1 && owner.restored == 0)
    }

    @MainActor @Test func escapeCancelsManualAndAutomaticScrollBeforeOrAfterTheFirstFrame() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = board.changeCount
        for input in [LiveScrollInput.manual, .keyboard, .automatic] {
            for frames in [0, 2] {
                let controls = LiveScrollControls(mode: .down, input: input, clipboard: board)
                defer { controls.close() }
                controls.update(frames)
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: controls.panel.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                #expect(controls.panel.performKeyEquivalent(with: event))
                #expect(controls.result == .cancel)
                #expect(board.changeCount == original)
            }
        }
    }

    @MainActor @Test func interruptedSamplingWaitsForExplicitOutputOrCancellation() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let previous = board.changeCount
        for input in [LiveScrollInput.manual, .automatic, .keyboard] {
            let controls = LiveScrollControls(mode: .down, input: input, clipboard: board)
            defer { controls.close() }
            controls.update(2, warning: "The selected window closed, moved, or changed size.")
            let wait = Task { @MainActor in try await controls.waitForOutput() }
            defer { wait.cancel() }
            try await Task.sleep(for: .milliseconds(30))
            #expect(controls.output == nil && controls.result == nil && board.changeCount == previous)
            controls.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: controls.panel))
            #expect(try await wait.value == nil)
            #expect(controls.result == .cancel && board.changeCount == previous)
        }
    }

    @MainActor @Test func liveLanguageChangesKeepTheScrollControlsAndPendingOutputIntact() throws {
        _ = NSApplication.shared
        let suite = "io.naveway.scroll." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = NavewayPreferences(defaults: defaults)
        preferences.language = .english
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controls = LiveScrollControls(mode: .left, input: .automatic, clipboard: board, preferences: preferences)
        defer { controls.close() }
        let frame = controls.panel.frame
        let root = try #require(controls.panel.contentView)
        func elements(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(elements) }
        let buttons = elements(root).compactMap { $0 as? NSButton }
        let start = try #require(buttons.first { $0.title == "Start Auto Scroll" })
        let copy = try #require(buttons.first { $0.title == "Copy PNG" })
        #expect(!copy.isEnabled)
        controls.update(3)
        start.performClick(nil)
        preferences.language = .simplifiedChinese
        #expect(!controls.automaticPaused && start.title == preferences.text("Pause Auto Scroll"))
        let warning = "Accessibility access changed. Scroll manually or Finish."
        controls.pauseAutomatic(warning)
        preferences.language = .english
        #expect(controls.automaticPaused && start.title == "Resume Auto Scroll")
        let labels = elements(root).compactMap { $0 as? NSTextField }
        #expect(labels.contains { $0.stringValue == warning })
        controls.finishAutomatic()
        preferences.language = .simplifiedChinese
        #expect(!start.isEnabled && start.title == preferences.text("Auto Scroll Ended"))
        #expect(controls.panel.frame == frame && controls.result == nil)
        let before = board.changeCount
        copy.performClick(nil)
        #expect(controls.output == .copyPNG(changeCount: before) && board.changeCount == before)
    }
}
