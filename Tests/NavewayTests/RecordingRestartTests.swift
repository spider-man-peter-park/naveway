import AppKit
import Testing
@testable import Naveway

@MainActor
struct RecordingRestartTests {
    private func withDrafts(audio: Bool = false,
                            run: (RecordingDrafts, [RecordingDrafts.Entry]) async throws -> Void) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingDrafts(root: root, filename: audio ? "Naveway Audio.m4a" : "Naveway Recording.mp4")
        for count in 1...2 { try Data(repeating: 7, count: count).write(to: store.create()) }
        let items = store.entries()
        try #require(items.count == 2)
        try await run(store, items)
    }

    private func checkCountdown(_ recorder: ScreenRecorder, restarting: Bool) async throws {
        let start = Task {
            if restarting {
                await recorder.restart(source: .window(0, owner: 0), systemAudio: false, microphone: false,
                                       delay: 3600, format: .mp4, frameRate: .fps30)
            } else {
                await recorder.start(source: .window(0, owner: 0), systemAudio: false, microphone: false,
                                     delay: 3600, format: .mp4, frameRate: .fps30)
            }
        }
        defer { start.cancel() }
        for _ in 0..<200 {
            if case .countdown = recorder.message { break }
            if recorder.message == "Recording cancelled." { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(recorder.phase == .starting)
        #expect(recorder.message == .countdown(3600))
        await recorder.stop()
        await start.value
        #expect(recorder.message == "Recording cancelled.")
    }

    @Test func keepingADraftDoesNotStopTheNextCountdown() async throws {
        try await withDrafts { drafts, items in
            let review = RecordingDraftReview { _ in .alertSecondButtonReturn }
            let recorder = ScreenRecorder(drafts: drafts, review: review, checkScreenAccess: { true })
            recorder.selectDraft(items[1])
            try await checkCountdown(recorder, restarting: true)
            #expect(recorder.selectedDraft == items[1])
            #expect(drafts.entries() == items)
        }
    }

    @Test func leavingAnIdleWindowCannotCancelALaterStart() async throws {
        let recorder = ScreenRecorder(drafts: nil, checkScreenAccess: { true })
        #expect(await recorder.prepareToLeave("quit"))
        try await checkCountdown(recorder, restarting: false)
        #expect(recorder.phase == .idle)
    }

    @Test(arguments: [false, true])
    func videoAccessLostDuringReviewKeepsTheSelectedDraft(microphone: Bool) async throws {
        try await withDrafts { drafts, items in
            var accepted = false
            let recorder = ScreenRecorder(drafts: drafts, review: .init { _ in
                accepted = true
                return .alertSecondButtonReturn
            }, checkScreenAccess: { microphone || !accepted }, checkMicrophoneAccess: {
                if accepted { await Task.yield(); return false }
                return true
            })
            recorder.selectDraft(items[1])
            await recorder.restart(source: .window(0, owner: 0), systemAudio: false, microphone: microphone,
                                   delay: 3600, format: .mov, frameRate: .fps30)
            #expect(accepted)
            #expect(recorder.phase == .ready && recorder.selectedDraft == items[1])
            let expected: RecordingMessage = microphone
                ? "Allow microphone access in System Settings to record your microphone."
                : "Allow screen recording in System Settings, then reopen Naveway."
            #expect(recorder.message == expected)
            #expect(drafts.entries() == items)
        }
    }

    @Test(arguments: MicrophoneRecorder.Source.allCases)
    func audioAccessLostDuringReviewKeepsTheSelectedDraft(source: MicrophoneRecorder.Source) async throws {
        try await withDrafts(audio: true) { drafts, items in
            var accepted = false
            let recorder = MicrophoneRecorder(drafts: drafts, review: .init { _ in
                accepted = true
                return .alertSecondButtonReturn
            }, checkAccess: { $0 == source && !accepted })
            recorder.selectDraft(items[1])
            await recorder.restart(source: source)
            #expect(accepted && recorder.phase == .ready && recorder.selectedDraft == items[1])
            let expected: RecordingMessage = source == .system
                ? "Allow screen recording and system audio in System Settings to record system audio."
                : "Allow microphone access in System Settings to record audio."
            #expect(recorder.message == expected)
            #expect(drafts.entries() == items)
        }
    }

    @Test(arguments: [false, true])
    func failedAudioRestartPrefersNewDataThenTheKeptDraft(partial: Bool) async throws {
        try await withDrafts(audio: true) { drafts, items in
            let recorder = MicrophoneRecorder(drafts: drafts, review: .init { _ in .alertSecondButtonReturn },
                makeMicrophone: { url, _ in
                    if partial { try Data([1, 2, 3]).write(to: url) }
                    throw CocoaError(.fileWriteUnknown)
                }, checkAccess: { _ in true })
            recorder.selectDraft(items[1])
            await recorder.restart(source: .microphone)
            let selected = try #require(recorder.selectedDraft)
            if partial { #expect(try Data(contentsOf: selected.id) == Data([1, 2, 3])) }
            else { #expect(selected == items[1]) }
            #expect(drafts.entries().count == (partial ? 3 : 2))
            #expect(items.allSatisfy { $0.isCurrent })
        }
    }

    @Test(arguments: [false, true])
    func changedFileCancelsTheDiscardAndRefreshesThePicker(audio: Bool) async throws {
        try await withDrafts(audio: audio) { drafts, items in
            var prompts = 0
            let changed = Data([4, 5, 6])
            let review = RecordingDraftReview { alert in
                prompts += 1
                #expect(alert.informativeText.contains(items[0].details(in: NavewayPreferences.shared.locale)))
                try? changed.write(to: items[0].id, options: .atomic)
                return .alertThirdButtonReturn
            }
            if audio {
                let recorder = MicrophoneRecorder(drafts: drafts, review: review)
                #expect(await !recorder.prepareToLeave("quit"))
                #expect(recorder.draftChoices == drafts.entries())
            } else {
                let recorder = ScreenRecorder(drafts: drafts, review: review)
                #expect(await !recorder.prepareToLeave("quit"))
                #expect(recorder.draftChoices == drafts.entries())
            }
            #expect(prompts == 1)
            let remaining = try Data(contentsOf: items[0].id)
            #expect(remaining == changed)
            #expect(items[1].isCurrent)
        }
    }

    @Test(arguments: [false, true])
    func discardNeedsBothPromptsForTheSameDraft(audio: Bool) async throws {
        try await withDrafts(audio: audio) { drafts, items in
            var prompts = 0
            let review = RecordingDraftReview { alert in
                prompts += 1
                #expect(alert.informativeText.contains(items[1].details(in: NavewayPreferences.shared.locale)))
                #expect(alert.buttons.count == (prompts == 1 ? 4 : 2))
                return prompts == 1 ? .alertThirdButtonReturn : .alertSecondButtonReturn
            }
            if audio {
                let recorder = MicrophoneRecorder(drafts: drafts, review: review)
                recorder.selectDraft(items[1])
                #expect(await recorder.prepareToLeave("quit"))
                #expect(recorder.selectedDraft == items[0])
            } else {
                let recorder = ScreenRecorder(drafts: drafts, review: review)
                recorder.selectDraft(items[1])
                #expect(await recorder.prepareToLeave("quit"))
                #expect(recorder.selectedDraft == items[0])
            }
            #expect(prompts == 2)
            #expect(drafts.entries() == [items[0]])
        }
    }

    @Test func cancelledReviewDoesNotDiscardEvenWhenConfirmationArrives() async throws {
        try await withDrafts { drafts, items in
            var prompts = 0
            let recorder = ScreenRecorder(drafts: drafts, review: .init { _ in
                prompts += 1
                if prompts == 1 { return .alertThirdButtonReturn }
                withUnsafeCurrentTask { $0?.cancel() }
                return .alertSecondButtonReturn
            })
            let review = Task { await recorder.prepareToLeave("quit") }
            #expect(await !review.value)
            #expect(prompts == 2 && recorder.selectedDraft == items[0])
            #expect(drafts.entries() == items)
        }
    }

    @Test func closingTheWindowDuringCountdownStillStopsThatCountdown() async throws {
        let recorder = ScreenRecorder(drafts: nil, checkScreenAccess: { true })
        let start = Task {
            await recorder.start(source: .window(0, owner: 0), systemAudio: false, microphone: false,
                                 delay: 3600, format: .mp4, frameRate: .fps30)
        }
        defer { start.cancel() }
        for _ in 0..<200 {
            if case .countdown = recorder.message { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(recorder.phase == .starting)
        try #require(await recorder.prepareToLeave("close the recording window"))
        await start.value
        #expect(recorder.phase == .idle && recorder.message == "Recording cancelled.")
    }
}
