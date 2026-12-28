import AppKit
import os
import Testing
@testable import Naveway

struct TextReplacementTests {
    @Test func cancellationDuringLastFocusCheckStopsReplacement() async {
        let job = Task {
            let saved = EditableSelection.Revision(text: "hello", range: .init(location: 0, length: 5))
            var checks = 0
            try EditableSelection.requireCurrent("editor", revision: saved, focused: {
                checks += 1
                if checks == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return "editor"
            }, currentRevision: { saved })
        }
        await #expect(throws: CancellationError.self) { try await job.value }
    }

    @Test func cancellationBeforeValidationDoesNotReadTheField() async {
        let job = Task {
            let saved = EditableSelection.Revision(text: "hello", range: nil)
            withUnsafeCurrentTask { $0?.cancel() }
            try EditableSelection.requireCurrent("editor", revision: saved, focused: { "editor" }) {
                Issue.record("Reading a cancelled field")
                return saved
            }
        }
        await #expect(throws: CancellationError.self) { try await job.value }
    }

    @Test func replacementKeepsTheExactBoundaryOfTheOriginalSelection() throws {
        let boundaries = [("", ""), (" ", "\n"), ("\t  ", " \r\n"), ("\u{3000}", "\u{00A0}"),
                          ("\r\n\t", "\u{2029}\n"), ("\u{00a0}", "\u{2028}")]
        for (leading, trailing) in boundaries {
            let original = leading + "Hello!" + trailing
            for translated in ["你好！", leading + "你好！" + trailing, "\n 你好！\t"] {
                let value = try EditableSelection.replacementText(original: original, translation: translated)
                #expect(value.utf16.elementsEqual((leading + "你好！" + trailing).utf16))
            }
        }
    }

    @Test func replacementLeavesTranslatedParagraphsAndCombiningMarksIntact() throws {
        let translation = "Cafe\u{301}\n\n\t第二段 🧑🏽‍💻"
        let value = try EditableSelection.replacementText(original: "\tOriginal text\r\n", translation: translation)
        #expect(value.utf16.elementsEqual(("\t" + translation + "\r\n").utf16))
        #expect(throws: NavewayScriptRequest.Failure.emptyTranslation) {
            try EditableSelection.replacementText(original: "Hello!", translation: "\t \r\n")
        }
        #expect(throws: NavewayScriptRequest.Failure.missingText) {
            try EditableSelection.replacementText(original: " \t ", translation: "Hello!")
        }
    }

    @MainActor @Test func silentSelectionAndFullFieldReturnExactlyTheWrittenText() async throws {
        for scope in [EditableSelection.Scope.selection, .field] {
            let result = OSAllocatedUnfairLock(initialState: [String]())
            let returned = try await InPlaceTranslation.replace(scope, in: 42, frontmost: { 42 }, capture: { mode, pid in
                #expect(mode == scope && pid == 42 && !Thread.isMainThread)
                return .init(text: "\tText  \r\n", apply: { output in
                    #expect(!Thread.isMainThread)
                    result.withLock { $0.append(output) }
                })
            }) { text in
                #expect(text == "\tText  \r\n")
                return "  译文\n"
            }
            #expect(returned == "\t译文  \r\n")
            #expect(result.withLock { $0 } == [returned])
        }
    }

    @MainActor @Test func changingTheForegroundAppBeforeOrDuringTranslationStopsTheNextStep() async {
        for step in 1...3 {
            let counts = OSAllocatedUnfairLock(initialState: [0, 0, 0])
            var checks = 0
            await #expect(throws: EditableSelection.Failure.changed) {
                try await InPlaceTranslation.replace(.selection, in: 100, frontmost: {
                    checks += 1
                    return checks == step ? 101 : 100
                }, capture: { _, _ in
                    counts.withLock { $0[0] += 1 }
                    return .init(text: "A", apply: { _ in counts.withLock { $0[2] += 1 } })
                }) { _ in
                    counts.withLock { $0[1] += 1 }
                    return "B"
                }
            }
            #expect(counts.withLock { $0 } == [step > 1 ? 1 : 0, step > 2 ? 1 : 0, 0])
        }
    }

    @MainActor @Test func silentTranslationNeverWritesEmptyOrCancelledOutput() async {
        for cancelled in [false, true] {
            let job = Task { @MainActor in
                try await InPlaceTranslation.replace(.field, in: 42, frontmost: { 42 }, capture: { _, _ in
                    .init(text: "Source", apply: { _ in Issue.record("Unexpected write") })
                }) { _ in
                    if cancelled { withUnsafeCurrentTask { $0?.cancel() } }
                    return cancelled ? "late result" : " \t\n"
                }
            }
            if cancelled {
                await #expect(throws: CancellationError.self) { try await job.value }
            } else {
                await #expect(throws: NavewayScriptRequest.Failure.emptyTranslation) { try await job.value }
            }
        }
    }

    @MainActor @Test func cancelledProviderCannotDismissOrChangeTheRetry() async throws {
        let window = TranslationProgressWindow(title: "Translating in Place…", show: { _ in })
        let jobs = InPlaceTranslation(window: window)
        var old: CheckedContinuation<Void, Never>?
        var current: CheckedContinuation<Void, Never>?
        var errors = 0
        var oldCompleted = false
        func waitUntil(_ ready: () -> Bool) async throws {
            for _ in 0..<500 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(4))
            }
            throw CocoaError(.userCancelled)
        }
        jobs.start { report in
            report(2)
            await withCheckedContinuation { old = $0 }
            report(100)
            oldCompleted = true
            throw CocoaError(.fileReadUnknown)
        } onFailure: { _ in errors += 1 }
        try await waitUntil { old != nil }
        #expect(jobs.isRunning && window.characterCount == 2)
        jobs.cancel()
        #expect(!jobs.isRunning && window.characterCount == nil)
        jobs.start { report in
            report(5)
            await withCheckedContinuation { current = $0 }
        } onFailure: { _ in errors += 1 }
        try await waitUntil { current != nil }
        jobs.start { _ in Issue.record("A second active request started") } onFailure: { _ in errors += 1 }
        old?.resume()
        try await waitUntil { oldCompleted }
        #expect(jobs.isRunning && window.characterCount == 5 && errors == 0)
        current?.resume()
        try await waitUntil { !jobs.isRunning }
        #expect(window.characterCount == nil && errors == 0)
    }
}
