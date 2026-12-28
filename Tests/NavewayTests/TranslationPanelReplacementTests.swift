import AppKit
import os
import Testing
@testable import Naveway

@MainActor
struct TranslationPanelReplacementTests {
    private typealias Writer = TranslationPanelReplacement

    private func makePanel() -> QuickToolPanel {
        _ = NSApplication.shared
        let panel = QuickToolPanel(contentRect: .init(x: 0, y: 0, width: 360, height: 200),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        return panel
    }

    private func waitFor(_ done: () -> Bool) async throws {
        for _ in 0..<300 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(done())
    }

    private final class Gate: Sendable {
        private let entered = OSAllocatedUnfairLock(initialState: false)
        private let resume = DispatchSemaphore(value: 0)
        var started: Bool { entered.withLock { $0 } }
        func release() { resume.signal() }
        func pause() throws {
            guard !Thread.isMainThread else {
                Issue.record("Editor access blocked the main thread")
                throw CancellationError()
            }
            entered.withLock { $0 = true }
            try #require(resume.wait(timeout: .now() + 4) == .success)
        }
    }

    @Test func closingWhileReadingCancelsBeforeAnyWrite() async throws {
        let panel = makePanel()
        let gate = Gate()
        defer { gate.release(); panel.close() }
        let ended = OSAllocatedUnfairLock(initialState: false)
        let writer = Writer(panel: panel, target: .init(check: { _, _ in
            try gate.pause()
            #expect(Task.isCancelled)
            ended.withLock { $0 = true }
        }, write: { _ in Issue.record("A dismissed selection was changed") }), frontmost: { 17 })
        writer.start("late", isCurrent: { true }, onFailure: { _ in Issue.record("Late alert") })
        try await waitFor { gate.started }
        #expect(writer.phase == .checking)
        panel.cancelOperation(nil)
        #expect(writer.phase == .idle && !panel.isVisible)
        gate.release()
        try await waitFor { ended.withLock { $0 } }
    }

    @Test(arguments: ["owner", "result", "screenshot", "hidden"])
    func stalePanelCannotWriteAfterAnEditorResponds(change: String) async throws {
        let panel = makePanel()
        let gate = Gate()
        defer { gate.release(); panel.close() }
        var application: pid_t = 17
        var current = true
        var errors = 0
        let writer = Writer(panel: panel, target: .init(check: { app, _ in
            #expect(app == 17)
            try gate.pause()
        }, write: { _ in Issue.record("Stale write") }), frontmost: { application })
        writer.start("text", isCurrent: { current }, onFailure: { _ in errors += 1 })
        try await waitFor { gate.started }
        switch change {
        case "owner": application = 22
        case "result": current = false
        case "screenshot": panel.choosingScreenshot = true
        default: panel.orderOut(nil)
        }
        gate.release()
        try await waitFor { writer.phase == .idle }
        #expect(errors == (change == "owner" || change == "screenshot" ? 1 : 0))
    }

    @Test func cancelledReadAndRepeatedPressesCannotInterfereWithANewWrite() async throws {
        let panel = makePanel()
        let read = Gate(), write = Gate()
        defer { read.release(); write.release(); panel.close() }
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let writes = OSAllocatedUnfairLock(initialState: [String]())
        let finished = OSAllocatedUnfairLock(initialState: false)
        let writer = Writer(panel: panel, target: .init(check: { _, _ in
            if checks.withLock({ $0 += 1; return $0 }) == 1 {
                try read.pause()
                finished.withLock { $0 = true }
                throw EditableSelection.Failure.changed
            }
        }, write: { value in
            writes.withLock { $0.append(value) }
            try write.pause()
        }), frontmost: { 17 })
        func start(_ text: String) {
            writer.start(text, isCurrent: { true }, onFailure: { _ in Issue.record("Unexpected failure") })
        }
        start("first")
        try await waitFor { read.started }
        start("second press")
        writer.cancel()
        start("retry")
        try await waitFor { write.started }
        read.release()
        try await waitFor { finished.withLock { $0 } }
        writer.cancel()
        start("press while writing")
        #expect(panel.isVisible && writer.phase == .writing)
        write.release()
        try await waitFor { writer.phase == .idle }
        #expect(!panel.isVisible)
        #expect(checks.withLock { $0 } == 3)
        #expect(writes.withLock { $0 } == ["retry"])
    }

    @Test func movingToTheSameWordDuringThePanelHandoffStopsTheWrite() async throws {
        let panel = makePanel()
        defer { panel.close() }
        let first = EditableSelection.Revision(text: "word", range: .init(location: 0, length: 4))
        let second = EditableSelection.Revision(text: "word", range: .init(location: 5, length: 4))
        let selected = OSAllocatedUnfairLock(initialState: first)
        var ownerChecks = 0
        let writer = Writer(panel: panel, target: .init(check: { _, _ in
            try EditableSelection.requireCurrent("editor", revision: first, focused: { "editor" }) {
                selected.withLock { $0 }
            }
        }, write: { _ in Issue.record("Changed the second occurrence") }), frontmost: {
            ownerChecks += 1
            if ownerChecks == 2 { selected.withLock { $0 = second } }
            return 17
        })
        var error: EditableSelection.Failure?
        writer.start("result", isCurrent: { true }, onFailure: { error = $0 as? EditableSelection.Failure })
        try await waitFor { writer.phase == .idle }
        #expect(ownerChecks == 2 && panel.isVisible && error == .changed)
    }

    @Test(arguments: [false, true])
    func closingOrResettingDuringFinalValidationStopsThePendingWrite(close: Bool) async throws {
        let panel = makePanel()
        let finalCheck = Gate()
        defer { finalCheck.release(); panel.close() }
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let ended = OSAllocatedUnfairLock(initialState: false)
        let writer = Writer(panel: panel, target: .init(check: { _, _ in
            if checks.withLock({ $0 += 1; return $0 }) == 2 {
                try finalCheck.pause()
                #expect(Task.isCancelled)
                ended.withLock { $0 = true }
            }
        }, write: { _ in Issue.record("Closed before the editor accepted the write") }), frontmost: { 17 })
        writer.start("new", isCurrent: { true }, onFailure: { _ in Issue.record("Late alert") })
        try await waitFor { finalCheck.started }
        if close { panel.close() } else { writer.invalidate() }
        finalCheck.release()
        try await waitFor { ended.withLock { $0 } }
        #expect(writer.phase == .idle && panel.isVisible != close)
    }

    @Test func missingPermissionAndUnconfirmedWriteKeepTheTranslationAvailable() async throws {
        let panel = makePanel()
        defer { panel.close() }
        let checks = OSAllocatedUnfairLock(initialState: 0)
        var errors: [EditableSelection.Failure] = []
        let writer = Writer(panel: panel, target: .init(check: { _, _ in
            if checks.withLock({ $0 += 1; return $0 }) == 1 { throw EditableSelection.Failure.permissionRequired }
        }, write: { _ in
            #expect(!Thread.isMainThread)
            throw EditableSelection.Failure.unconfirmed
        }), frontmost: { 17 })
        for _ in 0..<2 {
            writer.start("result", isCurrent: { true }, onFailure: { error in
                if let reason = error as? EditableSelection.Failure { errors.append(reason) }
            })
            try await waitFor { writer.phase == .idle }
            #expect(panel.isVisible)
        }
        #expect(errors == [.permissionRequired, .unconfirmed])
    }
}
