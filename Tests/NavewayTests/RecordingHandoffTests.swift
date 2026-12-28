import Foundation
import Testing
@testable import Naveway

struct RecordingHandoffTests {
    @Test func onlyAnExplicitStartStopAndBothNativeCompletionsMakeADraftEligible() {
        let draft = URL(fileURLWithPath: "/private/tmp/naveway-recording-fixture.mp4")
        for events: [RecordingHandoffRun.Event] in [[.streamStopped, .writerFinished], [.writerFinished, .streamStopped]] {
            var run = RecordingHandoffRun(request: UUID())
            let id = run.id
            run.attach(draft)
            #expect(run.completeDraft == nil)
            run.accept(.started, runID: id)
            run.accept(.explicitStop, runID: id)
            run.accept(events[0], runID: UUID())
            #expect(run.completeDraft == nil)
            run.accept(events[0], runID: id)
            #expect(run.completeDraft == nil)
            run.accept(events[1], runID: id)
            #expect(run.completeDraft == draft)
            run.accept(.failed, runID: id)
            #expect(run.completeDraft == nil)
        }
    }

    @Test func ordinaryClosingAndPrematureNativeFinishCannotCompleteAnExternalRun() {
        let draft = URL(fileURLWithPath: "/private/tmp/naveway-recording-fixture.mp4")
        var closed = RecordingHandoffRun(request: UUID())
        let id = closed.id
        closed.attach(draft)
        closed.accept(.explicitStop, runID: id)
        closed.accept(.started, runID: id)
        closed.accept(.writerFinished, runID: id)
        closed.accept(.explicitStop, runID: id)
        closed.accept(.streamStopped, runID: id)
        #expect(closed.completeDraft == nil)
        #expect(!closed.hasExplicitStop)
    }

    @Test func fileEvidenceRejectsSymlinkEmptyFileAndNonvideoContainer() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appending(path: "Fixture.mp4")
        try Data().write(to: movie)
        #expect(RecordingHandoffFile(url: movie) == nil)
        try Data("not video".utf8).write(to: movie)
        let evidence = try #require(RecordingHandoffFile(url: movie))
        #expect(await !evidence.isPlayableVideo())
        let alias = directory.appending(path: "Alias.mp4")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: movie)
        #expect(RecordingHandoffFile(url: alias) == nil)
    }

    @available(macOS 15.0, *)
    @MainActor @Test func restoredDraftCannotBeClaimedByANewRequest() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecordingDrafts(root: directory)
        let draft = try store.create(format: .mp4)
        try Data("restored draft".utf8).write(to: draft)
        let recorder = ScreenRecorder(drafts: store)
        #expect(recorder.phase == .ready && recorder.previewURL == draft)
        #expect(!recorder.reserveAutomation(for: UUID()) { _, _, _ in Issue.record("An old draft gained an automation origin") })
        #expect(recorder.automationToken == nil && !recorder.canSaveForAutomation)
        #expect(try Data(contentsOf: draft) == Data("restored draft".utf8))
    }

    @available(macOS 15.0, *)
    @MainActor @Test func screenPermissionDenialDoesNotRequestMicrophoneAccess() async {
        let recorder = ScreenRecorder(drafts: nil, checkScreenAccess: { false }, checkMicrophoneAccess: {
            Issue.record("Microphone access was requested before screen recording was allowed")
            return false
        })

        await recorder.start(source: .window(1, owner: 1), systemAudio: true, microphone: true,
                             delay: 0, format: .mp4, frameRate: .fps30)

        #expect(recorder.phase == .idle && recorder.previewURL == nil)
        #expect(recorder.message == "Allow screen recording in System Settings, then reopen Naveway.")
    }

    @available(macOS 15.0, *)
    @MainActor @Test func cancellingDuringMicrophoneAuthorizationKeepsTheCancellationMessage() async {
        var stopRecording: (() async -> Void)?
        let recorder = ScreenRecorder(drafts: nil, checkScreenAccess: { true }, checkMicrophoneAccess: {
            await stopRecording?()
            return false
        })
        stopRecording = { [weak recorder] in await recorder?.stop() }

        await recorder.start(source: .window(1, owner: 1), systemAudio: true, microphone: true,
                             delay: 0, format: .mp4, frameRate: .fps30)

        #expect(recorder.phase == .idle && recorder.previewURL == nil)
        #expect(recorder.message == "Recording cancelled.")
    }

    @available(macOS 15.0, *)
    @MainActor @Test func theRecordingControlsCancelOnlyTheReservedRequestDuringCountdown() async throws {
        let recorder = ScreenRecorder(drafts: nil, checkScreenAccess: { true })
        let request = UUID()
        var cancellations: [UUID] = []
        try #require(recorder.reserveAutomation(for: request) { token, status, _ in
            #expect(status == .cancelled)
            cancellations.append(token)
        })

        let display = CaptureDisplay(id: 1, permanentID: "fixture", name: "Fixture Display",
                                     frame: CGRect(x: 0, y: 0, width: 640, height: 480),
                                     pixels: CGSize(width: 640, height: 480))
        let start = Task {
            await recorder.start(source: .region(display: display, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)),
                                 systemAudio: false, microphone: false, delay: 30, format: .mp4, frameRate: .fps30,
                                 requestToken: request)
        }
        defer { start.cancel() }
        let clock = ContinuousClock()
        let startDeadline = clock.now + .seconds(2)
        while recorder.phase == .idle && clock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(recorder.phase == .starting)
        await recorder.stop(requestToken: UUID())
        #expect(recorder.automationToken == request && cancellations.isEmpty)

        recorder.stopFromControls()
        let stopDeadline = clock.now + .seconds(2)
        while recorder.phase == .starting && clock.now < stopDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(recorder.phase == .idle)
        await start.value
        #expect(cancellations == [request])
        #expect(recorder.automationToken == nil && !recorder.canSaveForAutomation && recorder.previewURL == nil)
    }
}
