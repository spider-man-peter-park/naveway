import Foundation
import Testing
@testable import Naveway

struct ClassifiedJunkTests {
    @MainActor @Test func singleLogReviewKeepsOnlyItsOriginalSnapshot() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let target = try write("Library/Logs/first.log.1", home: home)
        let other = try write("Library/Logs/second.log.2", home: home)
        let report = try ClassifiedJunk.scan(home: home)
        let logs = try #require(report.groups[.rotatedLogs])
        let log = try #require(logs.first { $0.id == target })
        let review = log.review(in: .rotatedLogs)
        let entry = try #require(review.selection.first)
        #expect(review.selection.map(\.id) == [target])
        #expect(entry.reason == JunkCategory.rotatedLogs.rawValue)
        #expect(entry.logicalFileBytes == 1)
        review.setIncluded(false, for: entry)
        let unrelated = try #require(logs.first { $0.id == other })
        review.setIncluded(true, for: .init(source: .junk(unrelated), reason: ""))
        #expect(review.selection.isEmpty)
        review.setIncluded(true, for: entry)
        try Data([2, 3]).write(to: target, options: .atomic)
        let result = await UnifiedCleanup.move(review.selection, running: { [] }, trash: { _ in
            Issue.record("The reviewed log was replaced before confirmation")
        })
        #expect(result.moved == 0 && result.failures.map(\.id) == [target])
        #expect(try Data(contentsOf: target) == Data([2, 3]))
        #expect(try Data(contentsOf: other) == Data([1]))
    }

    @Test func skipsHomebrewTargetsWithProgressFilesIncludingMixedCaseAndBrokenLinks() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let base = "Library/Caches/Homebrew/downloads/" + String(repeating: "a", count: 64) + "--"
        let ready = try write(base + "ready.tar.gz", home: home)
        for suffix in ["incomplete", "LOCK", "tmp", "part", "partial", "aria2", "download", "crdownload", "opdownload", "filepart"] {
            let path = base + suffix + ".tar.gz"
            _ = try write(path, home: home)
            _ = try write(path + "." + suffix, home: home)
        }
        _ = try write(base + "linked.tar.gz", home: home)
        try files.createSymbolicLink(at: home.appendingPathComponent(base + "linked.tar.gz.InCoMpLeTe"),
                                     withDestinationURL: home.appendingPathComponent("missing"))
        let classified = try ClassifiedJunk.scan(home: home)
        #expect(classified.groups[.homebrew]?.count == 1)
        #expect(classified.groups[.homebrew]?.first?.id.path == ready.path)
        #expect(classified.finderItems.count == 11)
        let unified = try UnifiedCleanup.scan(home: home)
        #expect(unified.groups[.classified]?.count == 1)
        #expect(unified.groups[.classified]?.first?.id.path == ready.path)
        #expect(unified.finderItems.map(\.id) == classified.finderItems.map(\.id))
        #expect(unified.overview(selecting: Set(unified.finderItems.map(\.id))).selection.isEmpty)
    }

    @Test func separatesHomebrewLocksFromOrdinaryDownloadsInOneProgressCheck() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let item = try write("Downloads/report.zip", home: home)
        _ = try write("Downloads/report.zip.LoCk", home: home)
        let progress = DownloadedItem.ProgressFiles()
        try progress.check(item)
        #expect(throws: CocoaError.self) { try progress.check(item, scope: .homebrew) }
        try progress.check(item)
        let report = try PersonalStorage.downloads.scan(home: home)
        #expect(report.finderItems.isEmpty && report.groups[.downloads]?.count == 2)
    }

    @MainActor @Test func rewrittenHomebrewArchiveBlocksTheEntireReview() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let path = "Library/Caches/Homebrew/downloads/" + String(repeating: "b", count: 64) + "--source.tar.gz"
        let target = try write(path, home: home)
        _ = try write("Library/Logs/DiagnosticReports/example.ips", home: home)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        let report = try UnifiedCleanup.scan(home: home)
        let entries = try #require(report.groups[.classified])
        try #require(entries.count == 2)
        let handle = try FileHandle(forWritingTo: target)
        try handle.write(contentsOf: Data([2]))
        try handle.close()
        try files.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        let outcome = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in })
        #expect(outcome.moved == 0 && outcome.skipped == 1)
        #expect(outcome.failures.map(\.id.path) == [target.path])
        #expect(try Data(contentsOf: target) == Data([2]))
    }

    @MainActor @Test func newHomebrewLockBlocksBothIndividualAndBatchMoves() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let path = "Library/Caches/Homebrew/downloads/" + String(repeating: "b", count: 64) + "--source.tar.gz"
        let source = try write(path, home: home)
        _ = try write("Library/Logs/DiagnosticReports/example.ips", home: home)
        let classified = try ClassifiedJunk.scan(home: home)
        let file = try #require(classified.groups[.homebrew]?.first)
        let unified = try UnifiedCleanup.scan(home: home)
        let entries = try #require(unified.groups[.classified])
        #expect(entries.count == 2)
        try file.verifyReady()
        let marker = try write(path + ".lock", home: home)
        #expect(throws: CocoaError.self) { try file.verifyReady() }
        let outcome = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in
            Issue.record("A newly locked transfer escaped preflight")
        })
        #expect(outcome.moved == 0 && outcome.failures.map(\.id.path) == [source.path])
        try files.removeItem(at: marker)
        try file.verifyReady()
    }

    @MainActor @Test func rechecksHomebrewProgressAfterMovingTheFirstConfirmedFile() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let report = try write("Library/Logs/DiagnosticReports/example.ips", home: home)
        let path = "Library/Caches/Homebrew/downloads/" + String(repeating: "c", count: 64) + "--bundle.zip"
        let source = try write(path, home: home)
        let result = try UnifiedCleanup.scan(home: home)
        let entries = try #require(result.groups[.classified])
        #expect(entries.map(\.id.path) == [report.path, source.path])
        let staging = home.appendingPathComponent("staged")
        let marker = home.appendingPathComponent(path + ".InComplete")
        let outcome = await UnifiedCleanup.move(entries, running: { [] }, trash: { url in
            guard url.path == report.path else { Issue.record("An active transfer reached Trash"); return }
            try FileManager.default.moveItem(at: url, to: staging)
            try Data().write(to: marker)
        })
        #expect(outcome.moved == 1 && outcome.failures.map(\.id.path) == [source.path])
        #expect(try Data(contentsOf: source) == Data([1]))
        try files.moveItem(at: staging, to: report)
    }

    @Test func classifiesOnlyNamedFileTypesWithinScopedFolders() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }

        let report = try write("Library/Logs/DiagnosticReports/app.ips", home: home)
        let retired = try write("Library/Logs/DiagnosticReports/Retired/process.crash", home: home)
        let rotation = try write("Library/Logs/Application/service.log.2.gz", home: home)
        let digest = String(repeating: "a", count: 64)
        let download = try write("Library/Caches/Homebrew/downloads/\(digest)--source.tar.gz", home: home)
        _ = try write("Library/Caches/Homebrew/downloads/\(digest)--pending.tar.gz.incomplete", home: home)
        _ = try write("Library/Caches/Homebrew/downloads/archive.tar.gz", home: home)
        _ = try write("Library/Logs/Application/service.log", home: home)
        let personal = try write("Documents/personal.crash", home: home)
        let alias = report.deletingLastPathComponent().appendingPathComponent("link.crash")
        try files.createSymbolicLink(at: alias, withDestinationURL: personal)

        let result = try ClassifiedJunk.scan(home: home)
        #expect(Set(result.groups[.diagnostics, default: []].map(\.item.url.path)) == [report.path, retired.path])
        #expect(result.groups[.rotatedLogs, default: []].map(\.item.url.path) == [rotation.path])
        #expect(result.groups[.homebrew, default: []].map(\.item.url.path) == [download.path])
    }

    @Test func verifiesSizeAndModificationTimeBeforeConfirmedTrash() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let url = try write("Library/Logs/DiagnosticReports/app.ips", home: home)
        let result = try ClassifiedJunk.scan(home: home)
        let item = try #require(result.groups[.diagnostics]?.first)
        try item.verifyReady()
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data([1, 2, 3, 4]))
        try handle.close()
        #expect(throws: CocoaError.self) { try item.verifyReady() }
    }

    @Test func scopesOldVSCodeDataToGeneratedFilesInEachEditionsCommitDirectory() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 60 * day)
        let commit = String(repeating: "a", count: 40)
        let digest = String(repeating: "b", count: 32)
        let support = "Library/Application Support/"
        let cache = support + "Code/CachedData/"
        let insiders = support + "Code - Insiders/CachedData/"
        let version = cache + commit + "/"
        let filename = "workbench.desktop.main-" + digest + ".code"

        func aged(_ relative: String, days: Int = 15) throws -> URL {
            let url = try write(relative, home: home)
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-Double(days) * day)], ofItemAtPath: url.path)
            return url
        }
        let stable = try aged(version + filename)
        let experimental = try aged(insiders + commit + "/" + filename)
        _ = try aged(version + "new-" + digest + ".code", days: 1)
        _ = try aged(version + "boundary-" + digest + ".code", days: 14)
        _ = try aged(version + "unknown.code")
        _ = try aged(version + "trailing-" + digest + ".code\n")
        _ = try aged(version + "pending-" + digest + ".code.tmp")
        _ = try aged(version + "nested/" + filename)
        _ = try aged(version + "chrome/" + filename)
        _ = try aged(cache + String(commit.dropLast()) + "/" + filename)
        _ = try aged(cache + String(repeating: "B", count: 40) + "/" + filename)
        _ = try aged(support + "Code/User/History/" + commit + "/" + filename)
        _ = try aged(support + "Code - Other/CachedData/" + commit + "/" + filename)
        let foreign = try aged("Documents/" + filename)
        try files.createSymbolicLink(at: stable.deletingLastPathComponent().appendingPathComponent("linked-" + digest + ".code"),
                                     withDestinationURL: foreign)
        try files.createSymbolicLink(at: home.appendingPathComponent(cache + String(repeating: "c", count: 40)),
                                     withDestinationURL: foreign.deletingLastPathComponent())

        let findings = try AppJunkRules.scan(home: home, now: now).groups[.codeData, default: []]
        #expect(findings.map(\.id.path) == [stable.path, experimental.path])
        let stableEntry = try #require(findings.first)
        let insidersEntry = try #require(findings.last)
        #expect(throws: CocoaError.self) { try stableEntry.verifyAppsClosed(["com.microsoft.VSCode"]) }
        #expect(throws: CocoaError.self) { try stableEntry.verifyAppsClosed(["com.microsoft.VSCode.helper.renderer"]) }
        try stableEntry.verifyAppsClosed(["com.microsoft.VSCodeInsiders.helper.renderer"])
        #expect(throws: CocoaError.self) { try insidersEntry.verifyAppsClosed(["com.microsoft.VSCodeInsiders.helper.renderer"]) }
        try stableEntry.verifyReady()

        let cacheRoot = home.appendingPathComponent(cache, isDirectory: true)
        let movedCache = home.appendingPathComponent("relocated-cache", isDirectory: true)
        try files.moveItem(at: cacheRoot, to: movedCache)
        try files.createSymbolicLink(at: cacheRoot, withDestinationURL: movedCache)
        #expect(throws: CocoaError.self) { try stableEntry.verifyReady() }
        let unchangedEdition = try AppJunkRules.scan(home: home, now: now).groups[.codeData, default: []]
        #expect(unchangedEdition.map(\.id.path) == [experimental.path])
    }

    @Test func reportsTruncatedVSCodeCodeCacheMatchesInClassifiedJunk() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let commit = String(repeating: "c", count: 40)
        let digest = String(repeating: "d", count: 32)
        for index in 0...600 {
            let url = try write("Library/Application Support/Code/CachedData/\(commit)/fixture-\(index)-\(digest).code", home: home)
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        }
        let report = try ClassifiedJunk.scan(home: home)
        #expect(report.groups[.codeData]?.count == 600)
        #expect(report.limitedAppResults)
    }

    @MainActor @Test func rechecksTheExtensionDirectoryEvenWhenIdentitySizeAndTimeArePreserved() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let cache = "Library/Application Support/Code/CachedExtensionVSIXs/"
        let extensionFiles = ["extension.vsixmanifest", "extension/package.json", "extension/icon.png"]
        let valid = try writeArchiveFixture(cache + "sample.lang-1.0.0", home: home, members: extensionFiles)
        let partial = try writeArchiveFixture(cache + "sample.incomplete-1.0.0", home: home, members: ["extension/package.json"])
        let other = try writeArchiveFixture(cache + "sample.misc-1.0.0", home: home, members: ["report.txt"])
        let truncated = try write(cache + "sample.download-1.0.0", home: home)
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: truncated)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for path in [valid, partial, other, truncated] {
            try files.setAttributes([.modificationDate: date], ofItemAtPath: path.path)
        }
        let items = try ClassifiedJunk.scan(home: home).groups[.codeExtensions, default: []]
        #expect(items.map(\.id) == [valid])
        let file = try #require(items.first)
        try file.verifyReady()
        let entry = UnifiedCleanup.Entry(source: .junk(file), reason: JunkCategory.codeExtensions.rawValue)
        let handle = try FileHandle(forWritingTo: valid)
        try handle.seek(toOffset: UInt64(file.item.bytes - 22))
        try handle.write(contentsOf: Data(repeating: 0, count: 22))
        try handle.close()
        try files.setAttributes([.modificationDate: date], ofItemAtPath: valid.path)
        try file.item.verify(in: file.root, directory: false, unchanged: true)
        #expect(throws: CocoaError.self) { try file.verifyReady() }
        let result = await UnifiedCleanup.move([entry], running: { [] }, trash: { _ in Issue.record("Moved corrupt package") })
        #expect(result.moved == 0 && result.failures.map(\.id) == [valid])
    }

    @MainActor @Test func skipsSharedAppCachesAndBlocksALinkAddedAfterTheReview() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let cache = try write("Library/Caches/go-build/aa/" + String(repeating: "a", count: 64) + "-d", home: home)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: cache.path)
        let cutoff = date.addingTimeInterval(7 * 86400)
        #expect(try ClassifiedJunk.scan(home: home, now: cutoff).groups[.goBuild] == nil)
        #expect(try UnifiedCleanup.scan(home: home, now: cutoff).groups[.classified] == nil)
        let report = try UnifiedCleanup.scan(home: home, now: cutoff.addingTimeInterval(1))
        let entry = try #require(report.groups[.classified]?.first)
        let second = home.appendingPathComponent("Preserve")
        try files.linkItem(at: cache, to: second)
        #expect(try ClassifiedJunk.scan(home: home).groups[.goBuild] == nil)
        let result = await UnifiedCleanup.move([entry], running: { [] }, trash: { _ in Issue.record("Moved shared file") })
        #expect(result.moved == 0 && result.failures.map(\.id) == [cache])
        #expect(files.fileExists(atPath: cache.path) && files.fileExists(atPath: second.path))
    }

    @Test func narrowsCategoriesWithoutAddingFinderOnlyFilesToTheCleanupSize() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let base = "Library/Caches/Homebrew/downloads/" + String(repeating: "b", count: 64) + "--Archive.zip"
        _ = try write(base, home: home)
        _ = try write(base + ".part", home: home)
        let report = try write("Library/Logs/DiagnosticReports/Example.ips", home: home)
        let scan = try ClassifiedJunk.scan(home: home)
        let byCategory = scan.filtered(by: "  诊断 ") { $0 == JunkCategory.diagnostics.rawValue ? "诊断报告" : $0 }
        #expect(byCategory.groups[.diagnostics]?.map(\.id) == [report])
        #expect(byCategory.measurement.logicalFileBytes == 1 && byCategory.finderItems.isEmpty)
        let only = scan.filtered(by: "archive.zip") { $0 }
        #expect(only.finderItems.count == 1 && only.measurement.count == 0 && only.measurement.logicalFileBytes == 0)
        #expect(scan.filtered(by: "missing") { $0 }.groups.isEmpty)
        #expect(scan.filtered(by: " ") { $0 }.measurement.count == 1)
    }

    @Test func distinguishesUnreadableExtensionCachesFromMissingOnes() throws {
        guard geteuid() != 0 else { return }
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Library/Application Support/Code/CachedExtensionVSIXs")
        #expect(try ClassifiedJunk.scan(home: home).unreadableFolders == 0)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        let scan = try ClassifiedJunk.scan(home: home)
        #expect(scan.firstDeniedPath?.path == root.path && scan.unreadableFolders == 1)
    }

    private func write(_ path: String, home: URL) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
        return url
    }
}
