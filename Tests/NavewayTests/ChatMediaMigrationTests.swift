import CryptoKit
import Darwin
import Foundation
import Testing
@testable import Naveway

struct ChatMediaMigrationTests {
    private struct Folders {
        let root: URL
        let source: URL
        let destination: URL
        let trash: URL

        init() throws {
            // /tmp and /var are symlinks on macOS. Use the physical directory, as the picker must.
            root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
            source = root.appendingPathComponent("profile")
            destination = root.appendingPathComponent("archive")
            trash = root.appendingPathComponent("test-trash")
            for folder in [source, destination, trash] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        @discardableResult
        func put(_ name: String, _ data: Data = Data("chat photo".utf8), in folder: URL? = nil) throws -> URL {
            let file = (folder ?? source).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            return file
        }

        func plan() throws -> MediaMigrationPlan { try ChatMediaMigration.preview(source: source, destination: destination) }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func previewListsMediaSizesAndOptionalOpaqueFilesOnlyWithinSource() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data(repeating: 9, count: 37)
        try f.put("account/Media/one.png", data)
        try f.put("chat.sqlite")
        try f.put("encrypted.dat")
        try f.put(".private/hidden.jpg")
        try f.put("Nested.app/Contents/inside.png")
        let outside = try f.put("outside.jpg", in: f.trash)
        try FileManager.default.createSymbolicLink(at: f.source.appendingPathComponent("linked.png"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: f.source.appendingPathComponent("linked-folder"), withDestinationURL: f.trash)
        let plan = try f.plan()
        #expect(plan.files.map(\.id) == ["account/Media/one.png"])
        #expect(plan.bytes == 37)
        let opaque = try ChatMediaMigration.preview(source: f.source, destination: f.destination, includeChatData: true)
        #expect(Set(opaque.files.map(\.id)) == ["account/Media/one.png", "encrypted.dat"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    @Test func copiesAndHashesBeforeExplicitlyTrashingOnlySelectedOriginal() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data((0..<1_100_000).map { UInt8(truncatingIfNeeded: $0) })
        let original = try f.put("nested/voice.amr", data)
        let other = try f.put("keep.jpg")
        let plan = try f.plan()
        let file = try #require(plan.files.first { $0.id == "nested/voice.amr" })
        let receipt = try ChatMediaMigration.copy(file, in: plan)
        let copy = f.destination.appendingPathComponent(file.id)
        #expect(receipt.sha256 == SHA256.hash(data: data))
        #expect(try Data(contentsOf: original) == data)
        #expect(try Data(contentsOf: copy) == data)
        let fakeTrash = f.trash.appendingPathComponent("voice.amr")
        try ChatMediaMigration.trashVerifiedOriginal(file, receipt: receipt, in: plan) { reviewed in
            #expect(reviewed == original)
            try FileManager.default.moveItem(at: reviewed, to: fakeTrash)
        }
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: fakeTrash) == data)
        #expect(try Data(contentsOf: copy) == data)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func refusesEqualNestedAndSymbolicRootFolders() throws {
        let f = try Folders()
        defer { f.clean() }
        let nested = f.source.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        for (source, destination) in [(f.source, f.source), (f.source, nested), (nested, f.source)] {
            #expect(throws: (any Error).self) { try ChatMediaMigration.preview(source: source, destination: destination) }
        }
        let alias = f.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.destination)
        #expect(throws: (any Error).self) { try ChatMediaMigration.preview(source: f.source, destination: alias) }
    }

    @Test func conflictingFileIsUntouchedAndCopyRetriesAfterConflictIsMoved() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data("original".utf8), existing = Data("unrelated".utf8)
        try f.put("a/b.png", data)
        let conflict = try f.put("a/b.png", existing, in: f.destination)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        #expect(try Data(contentsOf: conflict) == existing)
        try FileManager.default.moveItem(at: conflict, to: f.destination.appendingPathComponent("keep.png"))
        _ = try ChatMediaMigration.copy(row, in: plan)
        #expect(try Data(contentsOf: conflict) == data)
    }

    @Test func replacementAndDestinationSymlinkCannotEscapeTheChosenFolders() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("media/a.png")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let alias = f.destination.appendingPathComponent("media")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.trash)
        #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.moveItem(at: original, to: f.trash.appendingPathComponent("old.png"))
        try f.put(row.id, Data("replacement".utf8))
        #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        #expect(!FileManager.default.fileExists(atPath: f.destination.appendingPathComponent(row.id).path))
    }

    @Test func changedOrMissingCopyNeverAuthorizesTrashing() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("one.jpg")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        try Data("replaced or altered".utf8).write(to: copy)
        let noTrash: (URL) throws -> Void = { _ in Issue.record("An unverified original was passed to Trash.") }
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: noTrash)
        }
        try FileManager.default.removeItem(at: copy)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: noTrash)
        }
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func rejectsContentMismatchEvenWhenRecordedSizeTimeAndIdentityStillMatch() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data(repeating: 1, count: 24)
        let original = try f.put("video.mov", data)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        // Write different bytes in place, then restore the exact nanosecond timestamp.
        // Only the SHA-256 recheck can distinguish this file from the original receipt.
        let handle = try FileHandle(forWritingTo: copy)
        try handle.write(contentsOf: Data(repeating: 2, count: data.count))
        var times = [receipt.destinationStamp.modified, receipt.destinationStamp.modified]
        let rc = times.withUnsafeMutableBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) }
        #expect(rc == 0)
        var actual = stat()
        #expect(fstat(handle.fileDescriptor, &actual) == 0 && MediaFileStamp(actual) == receipt.destinationStamp)
        try handle.close()
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan) { _ in Issue.record("Invalid hash was accepted.") }
        }
        #expect(try Data(contentsOf: original) == data)
    }

    @Test func trashFailureLeavesVerifiedOriginalAvailableForRetry() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("one.jpg")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan) { _ in throw CocoaError(.fileWriteNoPermission) }
        }
        #expect(FileManager.default.fileExists(atPath: original.path))
        let recovered = f.trash.appendingPathComponent("one.jpg")
        try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan) {
            try FileManager.default.moveItem(at: $0, to: recovered)
        }
        #expect(FileManager.default.fileExists(atPath: recovered.path))
    }
}
