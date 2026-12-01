import Foundation
import Testing
@testable import Naveway

struct RecordingDraftsTests {
    @Test func recoveryAndFailedSaveLeaveVideoAvailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("drafts")
        let drafts = RecordingDrafts(root: root)
        let draft = try drafts.create()
        #expect(drafts.first() == nil)
        let video = Data([0, 17, 33])
        try video.write(to: draft)

        let relaunched = RecordingDrafts(root: root)
        #expect(relaunched.first()?.path == draft.path)
        #expect(throws: (any Error).self) {
            try relaunched.save(draft, to: directory.appendingPathComponent("missing/recording.mp4"))
        }
        #expect(try Data(contentsOf: draft) == video)

        let output = directory.appendingPathComponent("saved.mp4")
        try relaunched.save(draft, to: output)
        #expect(try Data(contentsOf: output) == video)
        #expect(relaunched.first() == nil)
    }

    @Test func creatingAndDiscardingAnotherDraftLeavesPriorVideoAvailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let existing = try drafts.create()
        try Data([4, 2]).write(to: existing)
        let second = try drafts.create()
        try Data([5]).write(to: second)
        try drafts.discard(second)
        #expect(drafts.first()?.path == existing.path)
        #expect(try Data(contentsOf: existing) == Data([4, 2]))
    }

    @Test func recoveryKeepsCallerRootWhenTheDirectoryHasAnAlias() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let actualRoot = folder.appendingPathComponent("actual")
        let aliasRoot = folder.appendingPathComponent("alias")
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: actualRoot, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: aliasRoot, withDestinationURL: actualRoot)

        let drafts = RecordingDrafts(root: aliasRoot)
        let original = try drafts.create()
        try Data([7, 12]).write(to: original)
        let recovered = try #require(drafts.first())
        #expect(recovered.path == original.path)
        #expect(drafts.containsData(recovered))
        try drafts.discard(recovered)
        #expect(drafts.first() == nil)
    }

    @Test func audioDraftsRetainFormatAndRemainSeparateFromVideo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioRoot = directory.appendingPathComponent("audio")
        let audio = RecordingDrafts(root: audioRoot, filename: "Naveway Audio.m4a")
        let video = RecordingDrafts(root: directory.appendingPathComponent("video"))
        let audioFile = try audio.create()
        let videoFile = try video.create()
        #expect(audioFile.pathExtension == "m4a")
        #expect(videoFile.pathExtension == "mp4")
        try Data([9, 3, 7]).write(to: audioFile)
        try Data([4, 2]).write(to: videoFile)

        let relaunchedAudio = RecordingDrafts(root: audioRoot, filename: "Naveway Audio.m4a")
        #expect(relaunchedAudio.first()?.path == audioFile.path)
        #expect(!relaunchedAudio.containsData(videoFile))
        #expect(throws: CocoaError.self) { try relaunchedAudio.discard(videoFile) }
        try relaunchedAudio.discard(audioFile)
        #expect(video.first()?.path == videoFile.path)
    }
}
