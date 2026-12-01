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
}
