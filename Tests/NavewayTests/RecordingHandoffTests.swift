import Darwin
import Foundation
import Testing
@testable import Naveway

struct RecordingHandoffTests {
    @Test func metadataUpdatesDoNotInvalidateUnchangedDraftsOrExportedRecordings() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingDrafts(root: root.appending(path: "Drafts", directoryHint: .isDirectory))
        for format in VideoRecordingFormat.allCases {
            let draft = try store.create(format: format)
            try Data("recording".utf8).write(to: draft)
            let entry = try #require(store.entries().first)
            let info = try #require(try InventoryItem.attributes(at: draft))
            // On filesystems without write generations, retain conservative change-time checks.
            guard case .generation = FileWriteVersion(draft.path, info: info) else { return }
            try #require(setxattr(draft.path, "io.naveway.fixture", "a", 1, 0, XATTR_CREATE) == 0)
            try #require(entry.isCurrent)
            let output = root.appending(path: "Output." + format.rawValue)
            let saved = try store.export(entry, to: store.destinationForSave(output))
            #expect(saved.outcome == .saved && store.entries().isEmpty)
            try #require(setxattr(output.path, "io.naveway.metadata", "b", 1, 0, XATTR_CREATE) == 0)
            #expect(saved.file.isCurrent)
            let handle = try FileHandle(forReadingFrom: output)
            defer { try? handle.close() }
            #expect(RecordingHandoffFile(url: output, descriptor: handle.fileDescriptor) == saved.file)
            #expect(try Data(contentsOf: output) == Data("recording".utf8))
        }
    }

    @Test func recordingEvidenceStillRejectsRestoredTimestampWritesAndChangedAccess() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let url = root.appending(path: "Recording.mov")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try Data([1, 2, 3]).write(to: url)
        try files.setAttributes([.modificationDate: date, .posixPermissions: 0o600], ofItemAtPath: url.path)
        let first = try #require(RecordingHandoffFile(url: url))
        let writer = try FileHandle(forWritingTo: url)
        try writer.write(contentsOf: Data([3, 2, 1]))
        try writer.close()
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let second = try #require(RecordingHandoffFile(url: url))
        #expect(first.bytes == second.bytes && first.modifiedAt == second.modifiedAt)
        #expect(!first.isCurrent)
        let info = try #require(try InventoryItem.attributes(at: url))
        if case .generation = FileWriteVersion(url.path, info: info) {
            #expect(first.relocated(to: url) == nil)
        }
        #expect(FileWriteVersion(descriptor: -1, info: info) ==
                .changeTime(seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec))
        try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        #expect(!second.isCurrent)
    }

    @Test func aNewRunForTheSameRequestCannotInheritThePreviousStopOrDraft() {
        let request = UUID()
        var first = RecordingHandoffRun(request: request)
        first.attach(URL(fileURLWithPath: "/fixture/first.mp4"))
        first.accept(.started, runID: first.id)
        first.accept(.explicitStop, runID: first.id)
        #expect(first.hasExplicitStop && first.draft != nil)

        var next = RecordingHandoffRun(request: request)
        next.accept(.writerFinished, runID: first.id)
        #expect(next.request == request && next.id != first.id)
        #expect(next.draft == nil && !next.hasExplicitStop && next.completeDraft == nil)
    }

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
