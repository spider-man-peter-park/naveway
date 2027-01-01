import Darwin
import Foundation
import Testing
@testable import Naveway

struct DirectoryCreationTimeTests {
    // A newly created directory and the exact timestamp observed again after
    // its metadata was written back through seconds since the Unix epoch.
    private let initial = 747_375_376
    private let persisted = 747_375_488

    private func setCreationTime(_ folder: URL, _ nanoseconds: Int) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var timestamp = timespec(tv_sec: 1_798_720_556, tv_nsec: nanoseconds)
        guard setattrlist(folder.path, &attributes, &timestamp, MemoryLayout<timespec>.size,
                          UInt32(FSOPT_NOFOLLOW)) == 0 else { throw POSIXError(.EIO) }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    @Test func conversionIsDirectionalAndCanCrossASecondBoundary() {
        let precise = timespec(tv_sec: 1_798_720_614, tv_nsec: 38_359_712)
        let truncated = timespec(tv_sec: 1_798_720_614, tv_nsec: 38_359_642)
        #expect(DirectoryCreationTime.matches(precise, truncated))
        #expect(!DirectoryCreationTime.matches(truncated, precise))
        let almost = timespec(tv_sec: 1_798_720_614, tv_nsec: 999_999_990)
        #expect(DirectoryCreationTime.matches(almost, timespec(tv_sec: 1_798_720_615, tv_nsec: 0)))
        #expect(!DirectoryCreationTime.matches(almost, timespec(tv_sec: 1_798_720_615, tv_nsec: 1)))
    }

    @Test func replacingAFolderWithTheExpectedTimestampStillRejectsTheExport() throws {
        try withFolder { root in
            let folder = root.appendingPathComponent("Export", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try setCreationTime(folder, initial)
            let destination = try CaptureExport.Destination(folder.appendingPathComponent("unapproved.png"))
            try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("Other"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try setCreationTime(folder, persisted)
            #expect(throws: CaptureExport.Failure.destinationChanged) { try destination.write { _ in } }
            #expect(!FileManager.default.fileExists(atPath: destination.url.path))
        }
    }

    @Test func savedFolderAndPendingExportSurviveTimeIntervalRoundTrip() throws {
        try withFolder { folder in
            try setCreationTime(folder, initial)
            let data = try JSONEncoder().encode(CaptureSaveFolder(folder))
            let destination = try CaptureExport.Destination(folder.appendingPathComponent("result.png"))
            try setCreationTime(folder, persisted)
            let restored = try #require(CaptureSaveFolder.load(data))
            #expect(CaptureSaveFolder.sameDirectory(try restored.resolve(), folder))
            try destination.write { try $0.write(contentsOf: Data([1, 2])) }
            #expect(try Data(contentsOf: destination.url) == Data([1, 2]))
        }
    }

    @Test func anArbitraryNearTimestampCannotAuthorizeASave() throws {
        try withFolder { folder in
            try setCreationTime(folder, initial)
            let saved = try CaptureSaveFolder(folder)
            let destination = try CaptureExport.Destination(folder.appendingPathComponent("unapproved.png"))
            for nanos in [initial + 1, persisted - 1, persisted + 1, 0] {
                try setCreationTime(folder, nanos)
                #expect(throws: CaptureSaveFolder.Failure.unavailable) { try saved.resolve() }
                #expect(throws: CaptureExport.Failure.destinationChanged) { try destination.write { _ in } }
                #expect(!FileManager.default.fileExists(atPath: destination.url.path))
            }
        }
    }

    @Test func recoveryRevalidatesBothFoldersWithoutDiscardingARoundedTimestamp() throws {
        try withFolder { root in
            let source = root.appendingPathComponent("Source", isDirectory: true)
            let staging = root.appendingPathComponent("Staging", isDirectory: true)
            for folder in [source, staging] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try setCreationTime(folder, initial)
            }
            let original = source.appendingPathComponent("sample")
            let moved = staging.appendingPathComponent("sample")
            try Data([9]).write(to: original)
            let receipt = try #require(TrashRecovery.move(original) { reviewed in
                try FileManager.default.moveItem(at: reviewed, to: moved)
                return moved
            })
            try setCreationTime(source, persisted + 1)
            #expect(throws: TrashRecovery.Failure.originalFolderChanged) { try TrashRecovery.restore(receipt) }
            try setCreationTime(source, persisted)
            try setCreationTime(staging, persisted - 1)
            #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.restore(receipt) }
            try setCreationTime(staging, persisted)
            try TrashRecovery.restore(receipt)
            #expect(receipt.isAtOriginalLocation)
            #expect(try Data(contentsOf: original) == Data([9]))
        }
    }

    @Test func aRoundedDirectoryRetainsItsReceiptButStillRequiresUnchangedContents() throws {
        try withFolder { root in
            let source = root.appendingPathComponent("Folder", isDirectory: true)
            let moved = root.appendingPathComponent("Moved", isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            let child = source.appendingPathComponent("sample")
            try Data([1]).write(to: child)
            try setCreationTime(source, initial)
            let receipt = try #require(TrashRecovery.move(source) { reviewed in
                try FileManager.default.moveItem(at: reviewed, to: moved)
                return moved
            })
            try setCreationTime(moved, persisted)
            #expect(TrashRecovery.pendingReceipt(receipt)?.id == receipt.id)
            try TrashRecovery.restore(receipt)
            #expect(receipt.isAtOriginalLocation)
            try setCreationTime(source, initial)
            let next = try #require(TrashRecovery.move(source) { reviewed in
                try FileManager.default.moveItem(at: reviewed, to: moved)
                return moved
            })
            try setCreationTime(moved, persisted)
            try Data([2, 3]).write(to: moved.appendingPathComponent("sample"))
            #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.restore(next) }
            #expect(!FileManager.default.fileExists(atPath: source.path))
        }
    }
}
