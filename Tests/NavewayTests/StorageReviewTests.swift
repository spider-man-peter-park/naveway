import Darwin
import Foundation
import Testing
@testable import Naveway

struct StorageReviewTests {
    private let files = FileManager.default

    private func fixtureRoot() throws -> URL {
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @discardableResult
    private func write(_ text: String, to relative: String, in volume: URL) throws -> URL {
        let url = volume.appendingPathComponent(relative)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func measuresTaggedSharedLocationsWithoutFollowingLinksOrCountingChildLocationsTwice() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let cache = try write("cache", to: "Library/Caches/Builder/entry", in: volume)
        let report = try write("report", to: "Library/Logs/DiagnosticReports/Example.ips", in: volume)
        try write("log", to: "Library/Logs/Vendor/application.log", in: volume)
        try write("nested", to: "Library/Logs/Vendor/DiagnosticReports/Example.ips", in: volume)
        try write("print", to: "private/var/log/cups/access_log", in: volume)
        try write("system", to: "private/var/log/install.log", in: volume)
        try write("store", to: "private/var/db/diagnostics/files/main", in: volume)
        try write("hidden", to: "Library/Caches/.hidden", in: volume)
        try write("other app revision", to: ".DocumentRevisions-V100/content", in: volume)
        try files.linkItem(at: cache, to: cache.deletingLastPathComponent().appendingPathComponent("hard-link"))
        try files.createSymbolicLink(at: cache.deletingLastPathComponent().appendingPathComponent("outside"),
                                     withDestinationURL: report.deletingLastPathComponent())

        let reportByLocation = Dictionary(uniqueKeysWithValues:
            try SharedStorageReading.scan(volume: volume).map { ($0.location, $0) })
        #expect(reportByLocation.count == 8)
        #expect(reportByLocation[.caches]?.state == .measured)
        #expect(reportByLocation[.caches]?.fileCount == 1)
        #expect(reportByLocation[.caches]?.logicalBytes == 5)
        #expect(reportByLocation[.libraryLogs]?.fileCount == 2)
        #expect(reportByLocation[.libraryLogs]?.logicalBytes == 9)
        #expect(reportByLocation[.reports]?.logicalBytes == 6)
        #expect(reportByLocation[.systemLogs]?.logicalBytes == 6)
        #expect(reportByLocation[.printLogs]?.logicalBytes == 5)
        #expect(reportByLocation[.unifiedLog]?.logicalBytes == 5)
        #expect(reportByLocation[.asl]?.state == .missing)
        #expect(try Data(contentsOf: cache) == Data("cache".utf8))
    }

    @Test func distinguishesBoundedMissingAndUnreadableLocationsFromAnEmptyFolder() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        try write("one", to: "Library/Caches/one", in: volume)
        try write("two", to: "Library/Caches/two", in: volume)
        let logs = SharedStorageLocation.libraryLogs.folder(in: volume)
        let reports = SharedStorageLocation.reports.folder(in: volume)
        let systemLogs = SharedStorageLocation.systemLogs.folder(in: volume)
        try files.createDirectory(at: logs, withIntermediateDirectories: true)
        try files.createDirectory(at: systemLogs, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.createSymbolicLink(at: reports, withDestinationURL: logs)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: systemLogs.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: systemLogs.path) }
        let reportByLocation = Dictionary(uniqueKeysWithValues:
            try SharedStorageReading.scan(volume: volume, limit: 1).map { ($0.location, $0) })
        #expect(reportByLocation[.caches]?.state == .partial)
        #expect(reportByLocation[.caches]?.fileCount == 1)
        #expect(reportByLocation[.libraryLogs]?.state == .measured)
        #expect(reportByLocation[.libraryLogs]?.fileCount == 0)
        #expect(reportByLocation[.reports]?.state == .unreadable)
        #expect(reportByLocation[.reports]?.directoryExists == false)
        #expect(reportByLocation[.unifiedLog]?.state == .missing)
        if geteuid() != 0 {
            #expect(reportByLocation[.systemLogs]?.state == .permissionDenied)
            #expect(reportByLocation[.systemLogs]?.directoryExists == true)
            #expect(reportByLocation[.diagnostics]?.state == .permissionDenied)
            #expect(reportByLocation[.diagnostics]?.directoryExists == false)
        }
    }

    @Test func reportsDeniedDescendantsAndPreservesTheFilesItCouldMeasure() throws {
        guard geteuid() != 0 else { return }
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let visible = try write("readable", to: "Library/Caches/Visible/entry", in: volume)
        let privateFile = try write("restricted", to: "Library/Caches/Restricted/entry", in: volume)
        let restricted = privateFile.deletingLastPathComponent()
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restricted.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path) }

        let cache = try #require(try SharedStorageReading.scan(volume: volume).first { $0.location == .caches })
        #expect(cache.state == .partialPermissions)
        #expect(cache.directoryExists && cache.fileCount == 1 && cache.logicalBytes == 8)
        #expect(try Data(contentsOf: visible) == Data("readable".utf8))
    }

    @MainActor @Test func finderOpensTheSelectedSharedFolderAndRefusesASameNamedReplacement() async throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        try write("unselected", to: "Library/Caches/cache", in: volume)
        try write("selected", to: "Library/Logs/DiagnosticReports/Example.ips", in: volume)
        let report = try #require(try SharedStorageReading.scan(volume: volume).first { $0.location == .reports })
        let folder = SharedStorageLocation.reports.folder(in: volume)
        var requests: [(URL, String)] = []
        func request(_ url: URL, _ bundle: String) async throws {
            requests.append((url, bundle))
        }

        try write("new report", to: "Library/Logs/DiagnosticReports/Later.ips", in: volume)
        try await report.openInFinder(using: request)
        #expect(requests.count == 1)
        #expect(requests.first?.0 == report.url)
        #expect(report.url.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
        #expect(requests.first?.1 == "com.apple.finder")

        let original = folder.deletingLastPathComponent().appendingPathComponent("Original Reports")
        try files.moveItem(at: folder, to: original)
        try write("replacement", to: "Library/Logs/DiagnosticReports/Example.ips", in: volume)
        await #expect(throws: SharedStorageReading.FinderFailure.folderChanged) {
            try await report.openInFinder(using: request)
        }
        #expect(requests.count == 1)
        #expect(try String(contentsOf: original.appendingPathComponent("Example.ips"), encoding: .utf8) == "selected")
    }

    @MainActor @Test func finderOpeningReportsRevokedFolderPermissionWithoutDispatching() async throws {
        guard geteuid() != 0 else { return }
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        try write("selected", to: "Library/Caches/cache", in: volume)
        let report = try #require(try SharedStorageReading.scan(volume: volume).first { $0.location == .caches })
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: report.url.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: report.url.path) }
        var didOpen = false

        await #expect(throws: SharedStorageReading.FinderFailure.permissionDenied) {
            try await report.openInFinder { _, _ in didOpen = true }
        }
        #expect(!didOpen)
    }

    @Test func sharedCleanupOffersAgedCachesAndFinishedReportsWithinTaggedLocations() throws {
        guard geteuid() != 0 else { return }
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let now = Date()
        let old = now.addingTimeInterval(-8 * 24 * 60 * 60)
        let cache = try write("cache", to: "Library/Caches/org.example.Tool/cache", in: volume)
        let desktop = try write("wallpaper", to: "Library/Caches/Desktop Pictures/image", in: volume)
        let spotlight = try write("index", to: "Library/Caches/com.apple.Spotlight/entry", in: volume)
        let colorSync = try write("profile", to: "Library/Caches/ColorSync/entry", in: volume)
        let aerial = try write("movie", to: "Library/Caches/com.apple.Aerial/entry", in: volume)
        let database = try write("database", to: "Library/Caches/org.example.Tool/live.sqlite", in: volume)
        let sidecar = try write("wal", to: "Library/Caches/org.example.Tool/live.sqlite-wal", in: volume)
        let linked = try write("linked", to: "Library/Caches/org.example.Tool/hard-link", in: volume)
        let fresh = try write("fresh", to: "Library/Caches/org.example.Tool/current", in: volume)
        for url in [cache, desktop, spotlight, colorSync, aerial, database, sidecar, linked] {
            try files.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let alias = linked.deletingLastPathComponent().appendingPathComponent("duplicate")
        try files.linkItem(at: linked, to: alias)
        try files.createSymbolicLink(at: linked.deletingLastPathComponent().appendingPathComponent("link"), withDestinationURL: cache)

        let payload = String(repeating: "x", count: 12_001)
        let report = try write("report", to: "Library/Logs/DiagnosticReports/Retired/finish.ips", in: volume)
        let log = try write(payload, to: "Library/Logs/org.example.Tool/app.log.1.gz", in: volume)
        let printLog = try write(payload, to: "private/var/log/cups/error_log.1.gz", in: volume)
        _ = try write(payload, to: "Library/Logs/org.example.Tool/app.log", in: volume)
        _ = try write("short", to: "Library/Logs/org.example.Tool/app.log.2", in: volume)
        _ = try write("metadata", to: "Library/Logs/DiagnosticReports/manifest.plist", in: volume)
        _ = try write(payload, to: "private/var/db/diagnostics/a.log.1.gz", in: volume)
        _ = try write(payload, to: "private/var/log/asl/a.log.1.gz", in: volume)
        _ = try write(payload, to: "Users/fixture/Documents/unrelated.log.1.gz", in: volume)

        let cleanup = try SharedSystemCleanupFile.scan(volume: volume, now: now)
        #expect(cleanup.groups[.systemCaches]?.map(\.id.path) == [cache.path])
        #expect(Set(cleanup.groups[.systemLogs, default: []].map(\.id.path)) == Set([report.path, log.path, printLog.path]))
        #expect(cleanup.overview(selecting: []).selection.isEmpty)
        #expect(cleanup.overview(selecting: [cache, fresh]).selection.map(\.id.path) == [cache.path])
    }

    @MainActor @Test func reviewedSharedCleanupBlocksAnOpenFileAndRevalidatesTheWholeSelection() async throws {
        guard geteuid() != 0 else { return }
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let cache = try write("cache", to: "Library/Caches/org.example.Tool/cache", in: volume)
        try files.setAttributes([.modificationDate: Date().addingTimeInterval(-9 * 24 * 60 * 60)], ofItemAtPath: cache.path)
        let report = try write("report", to: "Library/Logs/DiagnosticReports/fixture.ips", in: volume)
        let cleanup = try SharedSystemCleanupFile.scan(volume: volume)
        let entries = cleanup.overview(selecting: [cache, report]).selection
        #expect(entries.count == 2)
        let open = try FileHandle(forReadingFrom: report)
        defer { try? open.close() }

        let blocked = await UnifiedCleanup.move(entries, running: { ["org.example.Tool.helper.renderer"] }, trash: { _ in
            Issue.record("A shared file moved during a rejected preview")
        })
        #expect(blocked.moved == 0)
        #expect(Set(blocked.failures.map(\.id.path)) == Set([cache.path, report.path]))
        #expect(blocked.failures.contains { $0.message.hasPrefix("This shared file is open") })
        try open.close()
        try Data("changed".utf8).write(to: report, options: .atomic)

        let changed = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in
            Issue.record("A shared file moved after a reviewed file changed")
        })
        #expect(changed.moved == 0 && changed.failures.map(\.id.path) == [report.path])
        #expect(try Data(contentsOf: cache) == Data("cache".utf8))
    }

    @Test func readsOnlyTheChosenSketchDocumentAndShowsEarlierVersionsInDateOrder() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let chosen = try write("design fixture", to: "Design.SKETCH", in: volume)
        try write("unrelated", to: "Other.sketch", in: volume)
        let empty = try SketchDocumentVersions.scan(chosen)
        #expect(empty.versions.isEmpty)
        let earlier = SketchDocumentVersions.Version(date: Date(timeIntervalSince1970: 10), conflict: false)
        let later = SketchDocumentVersions.Version(date: Date(timeIntervalSince1970: 20), conflict: true)
        let undated = SketchDocumentVersions.Version(date: nil, conflict: false)
        let populated = try SketchDocumentVersions.scan(chosen) { url in
            #expect(url.path == chosen.path)
            return [earlier, undated, later]
        }
        #expect(populated.versions == [later, earlier, undated])
        #expect(try Data(contentsOf: chosen) == Data("design fixture".utf8))
    }

    @Test func sketchVersionReviewSeparatesConflictsAndUnknownSizesFromEmptyVersions() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let chosen = try write("current", to: "Review.sketch", in: volume)
        let plain = SketchDocumentVersions.Version(date: Date(timeIntervalSince1970: 10), conflict: false, bytes: 0)
        let newer = SketchDocumentVersions.Version(date: Date(timeIntervalSince1970: 11), conflict: true, bytes: 56)
        let unknown = SketchDocumentVersions.Version(date: nil, conflict: true)
        let report = try SketchDocumentVersions.scan(chosen) { _ in [unknown, plain, newer] }
        #expect(report.hasConflicts)
        #expect(report.displayedVersions(conflictsOnly: true) == [newer, unknown])
        #expect(report.displayedVersions(conflictsOnly: false).map(\.bytes) == [56, 0, nil])
        try report.verifyDocument()
        #expect(report.document.bytes == 7)
    }

    @Test func sketchVersionLookupRejectsInPlaceChangesDuringReviewAndBeforeOpening() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let chosen = try write("current", to: "Review.sketch", in: volume)
        let initial = try SketchDocumentVersions.scan(chosen) { _ in [] }
        let handle = try FileHandle(forWritingTo: chosen)
        defer { try? handle.close() }
        #expect(throws: CocoaError.self) {
            try SketchDocumentVersions.scan(chosen) { _ in
                try handle.write(contentsOf: Data("edited document".utf8))
                return []
            }
        }
        #expect(throws: CocoaError.self) { try initial.verifyDocument() }
        let refreshed = try SketchDocumentVersions.scan(chosen) { _ in [] }
        #expect(refreshed.document.identity == initial.document.identity)
        #expect(refreshed.document.bytes == 15)
        #expect(!refreshed.hasConflicts)
        try refreshed.verifyDocument()
    }

    @Test func sketchReviewRejectsSameSizeEditsWithTheOriginalDateRestored() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let chosen = try write("before", to: "Cover.sketch", in: volume)
        let date = Date(timeIntervalSince1970: 1_650_000_000)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: chosen.path)
        let original = try SketchDocumentVersions.scan(chosen) { _ in [] }
        #expect(throws: CocoaError.self) {
            try SketchDocumentVersions.scan(chosen) { url in
                let writer = try FileHandle(forWritingTo: url)
                try writer.write(contentsOf: Data("update".utf8))
                try writer.close()
                try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
                return []
            }
        }
        let changed = try SketchDocumentVersions.scan(chosen) { _ in [] }
        #expect(original.document.matchesVersion(of: changed.document))
        #expect(throws: CocoaError.self) { try original.verifyDocument() }
        try changed.verifyDocument()
    }

    @Test func refusesSketchDirectoriesAliasesAndOtherFileTypesBeforeQueryingVersions() throws {
        let volume = try fixtureRoot()
        defer { try? files.removeItem(at: volume) }
        let regular = try write("fixture", to: "Design.sketch", in: volume)
        let otherType = try write("fixture", to: "Other.png", in: volume)
        let symlink = volume.appendingPathComponent("Alias.sketch")
        let directory = volume.appendingPathComponent("Directory.sketch")
        try files.createSymbolicLink(at: symlink, withDestinationURL: regular)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)

        for url in [symlink, directory, otherType] {
            #expect(throws: CocoaError.self) {
                try SketchDocumentVersions.scan(url) { _ in
                    Issue.record("Unexpected version lookup")
                    return []
                }
            }
        }
    }
}
