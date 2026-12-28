import Foundation
import Testing
@testable import Naveway

struct PhotoSyncCacheTests {
    private let files = FileManager.default

    @Test(arguments: ["mhfd", "dfhm"])
    func previewsTheCacheAsOneMeasuredDirectory(header: String) throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let root = cacheFolder(in: home)
        let original = try write("Pictures/Original.jpg", in: home, content: "photo")
        _ = try write("Photo Database", in: root, content: header + "metadata")
        _ = try write("F00/T100.ithmb", in: root, content: "thumb")
        _ = try write("t101.ITHMB", in: root, content: "second")
        _ = try write("F01/.DS_Store", in: root, content: "info")
        _ = try write("Pictures/Photos Library.photoslibrary/iPod Photo Cache/Photo Database", in: home, content: header)
        _ = try write("Pictures/Photos Library.photoslibrary/iPod Photo Cache/F00/T100.ithmb", in: home, content: "other")

        let scan = try UnifiedCleanup.scan(home: home)
        let overview = scan.overview(selecting: [root])
        let entry = try #require(overview.selection.first)
        #expect(scan.groups[.photoSyncCaches]?.map(\.id.path) == [root.path])
        #expect(entry.isDirectory)
        #expect(entry.logicalFileBytes == 27)
        #expect(entry.measuredFileCount == 4)
        #expect(overview.overall.selected.count == 1)
        #expect(overview.overall.selected.logicalFileBytes == 27)
        #expect(overview.overall.selected.unmeasuredDirectories == 0)
        #expect(try Data(contentsOf: original) == Data("photo".utf8))
    }

    @Test func ignoresUnrecognizedLayoutsAndSymlinkedItems() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let root = cacheFolder(in: home)
        let index = try write("Photo Database", in: root, content: "JPEG")
        #expect(try PhotoSyncCache.scan(home: home) == nil)
        _ = try write("F00/T100.ithmb", in: root, content: "thumb")
        #expect(try PhotoSyncCache.scan(home: home) == nil)
        try Data("mhfd".utf8).write(to: index)
        let unknown = try write("F00/Original.jpg", in: root, content: "photo")
        #expect(try PhotoSyncCache.scan(home: home) == nil)
        let outside = try write("Pictures/Original.jpg", in: home, content: "photo")
        try files.removeItem(at: unknown)
        let link = root.appendingPathComponent("F00/T101.ithmb")
        try files.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(try PhotoSyncCache.scan(home: home) == nil)
        try files.removeItem(at: link)
        #expect(try PhotoSyncCache.scan(home: home) != nil)

        let moved = home.appendingPathComponent("Archived Cache", isDirectory: true)
        try files.moveItem(at: root, to: moved)
        try files.createSymbolicLink(at: root, withDestinationURL: moved)
        #expect(try UnifiedCleanup.scan(home: home).groups[.photoSyncCaches] == nil)
        #expect(try Data(contentsOf: outside) == Data("photo".utf8))
    }

    @MainActor
    @Test func rechecksITunesAndNestedChangesThenMovesTheConfirmedFolderTogether() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let root = cacheFolder(in: home)
        let index = try write("Photo Database", in: root, content: "mhfd")
        let thumbnail = try write("F00/T100.ithmb", in: root, content: "thumb")
        let original = try write("Pictures/Original.jpg", in: home, content: "photo")
        let report = try UnifiedCleanup.scan(home: home)
        let candidate = try #require(report.groups[.photoSyncCaches]?.first)
        let holding = home.appendingPathComponent("Recoverable", isDirectory: true)
        let move: @Sendable (URL) throws -> Void = { path in try FileManager.default.moveItem(at: path, to: holding) }

        let busy = await UnifiedCleanup.move([candidate], running: { ["com.apple.iTunes"] }, trash: move)
        #expect(busy.moved == 0 && busy.failures.map(\.id.path) == [root.path])

        try Data("final".utf8).write(to: thumbnail)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: thumbnail.path)
        let changed = await UnifiedCleanup.move([candidate], running: { [] }, trash: move)
        #expect(changed.moved == 0 && changed.failures.map(\.id.path) == [root.path])
        #expect(files.fileExists(atPath: root.path))

        let refreshed = try UnifiedCleanup.scan(home: home)
        let reviewed = try #require(refreshed.overview(selecting: [root]).selection.first)
        let completed = await UnifiedCleanup.move([reviewed], running: { [] }, trash: move)
        #expect(completed.moved == 1 && completed.failures.isEmpty)
        #expect(!files.fileExists(atPath: root.path))
        #expect(try Data(contentsOf: original) == Data("photo".utf8))
        try files.moveItem(at: holding, to: root)
        #expect(try Data(contentsOf: index) == Data("mhfd".utf8))
        #expect(try Data(contentsOf: thumbnail) == Data("final".utf8))
    }

    private func fixtureHome() -> URL {
        files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func cacheFolder(in home: URL) -> URL {
        home.appendingPathComponent("Pictures/iPod Photo Cache", isDirectory: true)
    }

    private func write(_ path: String, in folder: URL, content: String) throws -> URL {
        let url = folder.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        return url
    }
}
