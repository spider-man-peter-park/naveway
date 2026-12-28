import Foundation
import SQLite3
import Testing
@testable import Naveway

struct MacDownloadLogTests {
    @Test func reviewsTheExactDownloadLogAndRestoresItsBytes() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let neighbor = fixture.file.deletingLastPathComponent().appendingPathComponent("Unrelated.sqlite")
        try Data([1, 2, 3]).write(to: neighbor)
        let source = try Data(contentsOf: fixture.file)
        let log = try #require(try MacDownloadLog.load(home: fixture.home))
        #expect(log.item.url == fixture.file)
        #expect(log.item.bytes == Int64(source.count))

        let receipt = try #require(log.moveToTrash(journal: fixture.journal) { origin in
            try FileManager.default.moveItem(at: origin, to: fixture.trashed)
            return fixture.trashed
        })
        #expect(!FileManager.default.fileExists(atPath: fixture.file.path))
        #expect(try Data(contentsOf: fixture.trashed) == source)
        #expect(fixture.journal.snapshot().receipts.map(\.id) == [receipt.id])
        #expect(try Data(contentsOf: neighbor) == Data([1, 2, 3]))

        let restored = TrashRecovery.restore([receipt], journal: fixture.journal)
        #expect(restored.restored == [receipt.id] && restored.failures.isEmpty)
        #expect(try Data(contentsOf: fixture.file) == source)
        #expect(fixture.journal.snapshot().receipts.isEmpty)
    }

    @Test func keepsOpenChangedAndJournaledLogsInPlace() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let log = try #require(try MacDownloadLog.load(home: fixture.home))
        let open = try FileHandle(forReadingFrom: fixture.file)
        defer { try? open.close() }
        let move: (URL) throws -> URL? = { _ in
            Issue.record("A protected download log reached the move handler.")
            return nil
        }
        #expect(throws: MacDownloadLog.Failure.inUse) { try log.moveToTrash(journal: fixture.journal, using: move) }
        try open.close()

        let journal = URL(fileURLWithPath: fixture.file.path + "-wal")
        try Data([1]).write(to: journal)
        #expect(throws: MacDownloadLog.Failure.inUse) { try log.moveToTrash(journal: fixture.journal, using: move) }
        try FileManager.default.removeItem(at: journal)

        let update = try FileHandle(forWritingTo: fixture.file)
        try update.seekToEnd()
        try update.write(contentsOf: Data([2]))
        try update.close()
        #expect(throws: CocoaError.self) { try log.moveToTrash(journal: fixture.journal, using: move) }
        #expect(FileManager.default.fileExists(atPath: fixture.file.path))
        #expect(fixture.journal.snapshot().receipts.isEmpty)
    }

    @Test func rejectsSubstituteFilesAndShowsMissingAsEmpty() throws {
        let fixture = try makeFixture()
        let files = FileManager.default
        defer { try? files.removeItem(at: fixture.home) }
        try files.moveItem(at: fixture.file, to: fixture.trashed)
        #expect(try MacDownloadLog.load(home: fixture.home) == nil)
        try files.createSymbolicLink(at: fixture.file, withDestinationURL: fixture.trashed)
        #expect(throws: MacDownloadLog.Failure.unavailable) { try MacDownloadLog.load(home: fixture.home) }
        try files.removeItem(at: fixture.file)
        try Data("Other content".utf8).write(to: fixture.file)
        #expect(throws: MacDownloadLog.Failure.unavailable) { try MacDownloadLog.load(home: fixture.home) }
    }

    private func makeFixture() throws -> (home: URL, file: URL, trashed: URL, journal: TrashRecoveryJournal) {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let folder = home.appendingPathComponent("Library/Preferences")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(MacDownloadLog.filename)
        var database: OpaquePointer?
        let opened = sqlite3_open(file.path, &database)
        defer { sqlite3_close(database) }
        try #require(opened == SQLITE_OK)
        try #require(sqlite3_exec(database, "CREATE TABLE fixture (label TEXT); INSERT INTO fixture VALUES ('Naveway');",
                                 nil, nil, nil) == SQLITE_OK)
        let journal = TrashRecoveryJournal(directory: home.appendingPathComponent("Recovery"), requiresSystemTrash: false)
        return (home, file, home.appendingPathComponent("Trashed.sqlite"), journal)
    }
}
