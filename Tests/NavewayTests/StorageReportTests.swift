import Darwin
import Foundation
import Testing
@testable import Naveway

struct StorageReportTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func largestFilesRespectLimitWithoutTruncatingTotals() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, bytes) in [("small", 1), ("largest", 20), ("tie-z", 8), ("tie-a", 8)] {
            try Data(repeating: 0, count: bytes).write(to: root.appendingPathComponent(name))
        }

        let report = try StorageReport.scan(root, limit: 2)
        #expect(report.count == 4)
        #expect(report.bytes == 37)
        #expect(report.largest.map(\.url.lastPathComponent) == ["largest", "tie-a"])
        let totalsOnly = try StorageReport.scan(root, limit: 0)
        #expect(totalsOnly.count == 4)
        #expect(totalsOnly.bytes == 37)
        #expect(totalsOnly.largest.isEmpty)
    }

    @Test func scanSkipsLinksAndBundleContents() throws {
        let files = FileManager.default
        let root = try temporaryFolder()
        let outside = try temporaryFolder()
        defer {
            try? files.removeItem(at: root)
            try? files.removeItem(at: outside)
        }
        let ordinary = root.appendingPathComponent("ordinary")
        let external = outside.appendingPathComponent("external")
        try Data([1, 2, 3]).write(to: ordinary)
        try Data(repeating: 0, count: 100).write(to: external)
        try files.createSymbolicLink(at: root.appendingPathComponent("file-link"), withDestinationURL: external)
        try files.createSymbolicLink(at: root.appendingPathComponent("directory-link"), withDestinationURL: outside)
        let contents = root.appendingPathComponent("Fixture.app/Contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "example.naveway.fixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let report = try StorageReport.scan(root)
        #expect(report.count == 1)
        #expect(report.bytes == 3)
        let scanned = try #require(report.largest.first)
        #expect(scanned.url.standardizedFileURL == ordinary.standardizedFileURL)
        try scanned.verify(in: root, directory: false)
    }

    @Test func reportsTheDeniedFolderAndKeepsReadableFileResultsUntilRescan() throws {
        guard geteuid() != 0 else { return }
        let files = FileManager.default
        let root = try temporaryFolder()
        defer { try? files.removeItem(at: root) }
        let denied = root.appendingPathComponent("Restricted", isDirectory: true)
        try files.createDirectory(at: denied, withIntermediateDirectories: true)
        try Data([1]).write(to: root.appendingPathComponent("ordinary"))
        try Data([2]).write(to: denied.appendingPathComponent("hidden"))
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let scan = try StorageReport.scan(root, largerThan: 0)
        #expect(scan.unreadable == 1)
        let affected = try #require(scan.firstDeniedPath)
        #expect(InventoryItem.physicalSystemPath(affected).path == InventoryItem.physicalSystemPath(denied).path)
        #expect(scan.largest.map(\.url.lastPathComponent) == ["ordinary"])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
        let next = try StorageReport.scan(root)
        #expect(next.unreadable == 0 && next.firstDeniedPath == nil && next.count == 2)
    }

    @Test func verificationRejectsAReplacementAndRedirectedAncestor() throws {
        let files = FileManager.default
        let root = try temporaryFolder()
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        let original = folder.appendingPathComponent("item")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: original)
        let entry = try #require(InventoryItem(url: original))
        try entry.verify(in: root, directory: false)
        try files.moveItem(at: original, to: folder.appendingPathComponent("previous"))
        try Data([1]).write(to: original)
        #expect(throws: CocoaError.self) { try entry.verify(in: root, directory: false) }

        let replacement = try #require(InventoryItem(url: original))
        let moved = root.appendingPathComponent("moved")
        try files.moveItem(at: folder, to: moved)
        try files.createSymbolicLink(at: folder, withDestinationURL: moved)
        #expect(throws: CocoaError.self) { try replacement.verify(in: root, directory: false) }
    }

    @Test func verifiesFilesEnumeratedThroughASystemAliasAndRejectsRedirectedFolders() throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("scanned", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        for name in ["first", "second"] {
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent(name))
        }

        let report = try StorageReport.scan(root)
        #expect(report.largest.count == 2)
        let item = try #require(report.largest.first)
        try item.verify(in: root, directory: false, unchanged: true)
        let review = try #require(LargeFileCleanup(report: report, filters: nil, selection: [item.id]))
        #expect(try review.checkedURL(for: item) == item.url)
        let duplicates = try DuplicateReport.scan(root)
        #expect(duplicates.groups.map { $0.files.map(\.url.lastPathComponent) } == [["first", "second"]])

        let displaced = root.appendingPathComponent("displaced", isDirectory: true)
        try files.moveItem(at: folder, to: displaced)
        try files.createSymbolicLink(at: folder, withDestinationURL: displaced)
        #expect(throws: CocoaError.self) { try item.verify(in: root, directory: false, unchanged: true) }
    }

    private func reviewFixture(_ root: URL) throws -> (report: StorageReport, review: LargeFileCleanup) {
        for (name, size) in [("First.mov", 30), ("Second.mov", 20), ("Third.txt", 10)] {
            try Data(repeating: 2, count: size).write(to: root.appendingPathComponent(name))
        }
        let report = try StorageReport.scan(root)
        let selection = Set(report.largest.prefix(2).map(\.id))
        let review = try #require(LargeFileCleanup(report: report, filters: nil, selection: selection))
        return (report, review)
    }

    @Test func selectedLargeFilesAreOrderedAndLimitedToTheCurrentReport() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (report, review) = try reviewFixture(root)
        #expect(review.items.map(\.url.lastPathComponent) == ["First.mov", "Second.mov"])
        #expect(review.bytes == 50)
        #expect(LargeFileCleanup(report: report, filters: nil, selection: []) == nil)
        let other = root.appendingPathComponent("Unlisted")
        #expect(LargeFileCleanup(report: report, filters: nil, selection: [review.items[0].url, other]) == nil)
        #expect(throws: (any Error).self) { try review.checkedURL(for: report.largest[2]) }
        #expect(try review.checkedURL(for: review.items[0]) == review.items[0].url)
    }

    @Test func largeFileReviewRejectsHiddenResultsAfterFiltering() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = try reviewFixture(root).review
        for file in review.items {
            let handle = try FileHandle(forWritingTo: file.url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 50_000_000 + UInt64(file.bytes))
        }
        let report = try StorageReport.scan(root, largerThan: 50_000_000)
        let selection = Set(review.items.map(\.url))
        var filter = LargeFileFilters(kind: .videos)
        #expect(LargeFileCleanup(report: report, filters: filter, selection: selection)?.items == report.largest)
        filter.query = "First"
        #expect(LargeFileCleanup(report: report, filters: filter, selection: selection) == nil)
        let first = try #require(LargeFileCleanup(report: report, filters: filter, selection: [review.items[0].id]))
        #expect(first.items.count == 1)
        filter.kind = .documents
        #expect(LargeFileCleanup(report: report, filters: filter, selection: [review.items[0].id]) == nil)
    }

    private func reviseWithoutChangingSizeOrDate(_ file: URL, byte: UInt8) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data([byte]))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: file.path)
    }

    @MainActor @Test func changedFileWithRestoredDateBlocksPreviewAndTheWholeReview() async throws {
        let root = InventoryItem.physicalSystemPath(try temporaryFolder())
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = ["One.bin", "Two.bin"].map { root.appendingPathComponent($0) }
        for url in urls { try writeFixture(url) }
        let report = try StorageReport.scan(root)
        let review = try #require(LargeFileCleanup(report: report, filters: nil, selection: Set(urls)))
        let item = try #require(review.items.last)
        _ = try Data(contentsOf: item.url)
        #expect(try review.checkedURL(for: item) == item.url)
        try reviseWithoutChangingSizeOrDate(item.url, byte: 5)
        let current = try #require(InventoryItem(url: item.url))
        try #require(item.identity == current.identity && item.bytes == current.bytes)
        try #require(item.modifiedSeconds == current.modifiedSeconds && item.modifiedNanoseconds == current.modifiedNanoseconds)
        #expect(throws: TrashRecovery.Failure.reviewedItemChanged) { try review.checkedURL(for: item) }
        #expect(throws: TrashRecovery.Failure.reviewedItemChanged) { try report.folders.previewURL(item) }
        let result = await review.move { _ in }
        #expect(result.moved == 0 && result.skipped == 1 && result.failures.map(\.id) == [item.url])
        #expect(throws: TrashRecovery.Failure.reviewedItemChanged) {
            try TrashRecovery.move(item.url, reviewed: item, using: { _ in nil })
        }
        let fresh = try StorageReport.scan(root)
        let retry = try #require(LargeFileCleanup(report: fresh, filters: nil, selection: Set(urls)))
        let retried = await retry.move { _ in }
        #expect(retried.moved == 2)
    }

    private func writeFixture(_ url: URL) throws {
        try Data([1, 2, 3, 4]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
    }

    @MainActor @Test func equalLengthRewriteDuringTheFirstMoveBlocksTheNextMove() async throws {
        let root = InventoryItem.physicalSystemPath(try temporaryFolder())
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = ["One.bin", "Two.bin"].map { root.appendingPathComponent($0) }
        for url in urls { try writeFixture(url) }
        let report = try StorageReport.scan(root)
        let review = try #require(LargeFileCleanup(report: report, filters: nil, selection: Set(urls)))
        let second = review.items[1].url
        let result = await review.move { url in
            if url != second { try reviseWithoutChangingSizeOrDate(second, byte: 9) }
        }
        #expect(result.moved == 1 && result.failures.map(\.id) == [second])
        #expect(try Data(contentsOf: second) == Data([9, 2, 3, 4]))
    }

    @MainActor @Test func changedLargeFileBlocksPreviewAndAllMoves() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = try reviewFixture(root).review
        let changed = review.items[1]
        try Data(repeating: 9, count: 20).write(to: changed.url, options: .atomic)
        #expect(throws: (any Error).self) { try review.checkedURL(for: changed) }
        let result = await review.move { _ in Issue.record("Preflight must finish before any file moves.") }
        #expect(result.moved == 0 && result.skipped == 1)
        #expect(result.failures.map(\.id) == [changed.url])
    }

    @MainActor @Test func replacedScanRootIsRejectedEvenIfItsFilesWereMovedBack() async throws {
        let parent = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("Files", isDirectory: true)
        let old = parent.appendingPathComponent("Saved", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        let review = try reviewFixture(root).review
        try manager.moveItem(at: root, to: old)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        for item in review.items {
            try manager.moveItem(at: old.appendingPathComponent(item.url.lastPathComponent), to: item.url)
            try item.verify(in: root, directory: false, unchanged: true)
        }
        let result = await review.move { _ in Issue.record("The reviewed folder was replaced.") }
        #expect(result.moved == 0 && result.failures.count == 2)
    }

    @MainActor @Test func largeFileMoveChecksTheNextFileAgainAfterTheFirstMove() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = try reviewFixture(root).review
        let second = review.items[1].url
        let result = await review.move { url in
            #expect(url == review.items[0].url)
            try Data([0]).write(to: second)
        }
        #expect(result.moved == 1)
        #expect(result.failures.map(\.id) == [second])
    }

    @MainActor @Test func cancelledLargeFileReviewDoesNotTouchAnyFile() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = try reviewFixture(root).review
        let operation = Task { @MainActor in
            await review.move { _ in Issue.record("The review was cancelled.") }
        }
        operation.cancel()
        let result = await operation.value
        #expect(result.cancelled && result.moved == 0 && result.skipped == 2)
        #expect(result.failures.isEmpty)
    }

    @MainActor @Test func approvedLargeFileBatchCanRestoreFromAnIsolatedTrash() async throws {
        let root = try temporaryFolder()
        let trash = try temporaryFolder()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: trash)
        }
        let (report, review) = try reviewFixture(root)
        let journal = TrashRecoveryJournal(directory: trash.appendingPathComponent("Records", isDirectory: true),
                                           requiresSystemTrash: false)
        let result = await review.move { url in
            let file = try #require(review.items.first { $0.url == url })
            _ = try TrashRecovery.move(url, journal: journal, reviewed: file) { source in
                let destination = trash.appendingPathComponent(source.lastPathComponent)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            }
        }
        #expect(result.moved == 2 && result.failures.isEmpty)
        let receipts = journal.snapshot().receipts
        #expect(receipts.count == 2)
        #expect(try StorageReport.scan(root).largest.map(\.url) == [report.largest[2].url])
        _ = TrashRecovery.restore(receipts, journal: journal)
        #expect(journal.snapshot().receipts.isEmpty)
        for file in report.largest { try file.verify(in: root, directory: false, unchanged: true) }
    }

    private func groupedFile(_ name: String, in root: URL, bytes: UInt64, accessed: Date) throws -> InventoryItem {
        let url = root.appendingPathComponent(name)
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: bytes)
        try handle.close()
        let timestamp = timeval(tv_sec: Int(accessed.timeIntervalSince1970), tv_usec: 0)
        var times = [timestamp, timestamp]
        try #require(utimes(url.path, &times) == 0)
        return try #require(InventoryItem(url: url))
    }

    @Test(arguments: ["en_US", "zh_Hans", "fr_FR"])
    func roundedFileSizesCannotAppearToBelongToTheWrongBand(identifier: String) {
        let locale = Locale(identifier: identifier)
        let compact = ByteCountFormatStyle(style: .file, locale: locale)
        let exact = ByteCountFormatStyle(style: .file, includesActualByteCount: true, locale: locale)
        for (bytes, cutoff): (Int64, Int64) in [(50_000_001, 50_000_000), (99_999_999, 100_000_000),
                                               (499_999_999, 500_000_000), (999_999_999, 1_000_000_000)] {
            let label = LargeFileBand.sizeLabel(bytes, locale: locale)
            #expect(label != cutoff.formatted(compact))
            if bytes.formatted(compact) == cutoff.formatted(compact) {
                #expect(label == bytes.formatted(exact))
            }
        }
        for bytes: Int64 in [50_000_000, 61_234_567, 100_000_000, 500_000_000, 1_000_000_000, .max] {
            #expect(LargeFileBand.sizeLabel(bytes, locale: locale) == bytes.formatted(compact))
        }
    }

    @Test func sizeGroupsPreserveAllBoundaryFilesAndTotals() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let lengths: [UInt64] = [0, 50_000_000, 50_000_001, 99_999_999, 100_000_000, 499_999_999,
                                 500_000_000, 999_999_999, 1_000_000_000]
        for bytes in lengths { _ = try groupedFile(String(bytes), in: root, bytes: bytes, accessed: now) }
        let report = try StorageReport.scan(root)
        let groups = LargeFileGrouping.size.groups(report.largest, scannedAt: now)
        #expect(groups.map(\.title) == ["1 GB and up", "500 MB–1 GB", "100–500 MB", "50–100 MB", "50 MB or less"])
        #expect(groups.map { $0.files.count } == [1, 2, 2, 2, 2])
        #expect(groups.flatMap(\.files) == report.largest)
        #expect(groups.reduce(0) { $0 + $1.bytes } == report.bytes)
        let filtered = report.files(matching: LargeFileFilters())
        #expect(LargeFileGrouping.size.groups(filtered, scannedAt: now).count == 4)
    }

    @Test func fileTypeGroupsMatchFiltersAndRespectDescendingSize() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["A.MOV", "B.mkv", "C.dmg", "D", "E.pdf", "F.png", "G.flac"]
        for (i, name) in names.enumerated() {
            _ = try groupedFile(name, in: root, bytes: 60_000_000 + UInt64(i), accessed: Date())
        }
        let report = try StorageReport.scan(root)
        let groups = LargeFileGrouping.type.groups(report.largest, scannedAt: report.scannedAt)
        #expect(groups.count == 6)
        for group in groups {
            let type = try #require(LargeFileKind(rawValue: group.title))
            #expect(group.files == report.files(matching: LargeFileFilters(kind: type)))
        }
        let movies = try #require(groups.first { $0.title == LargeFileKind.videos.rawValue })
        #expect(movies.files.map(\.url.lastPathComponent) == ["B.mkv", "A.MOV"])
    }

    @Test func accessGroupsAndFiltersRespectFractionsOfTheCutoffAndScanSecond() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_747_413_000.5)
        let week = try #require(LargeFileAge.week.cutoff(now: now))
        let cases = [("old", week, 250_000), ("z-cutoff", week, 500_000), ("a-after", week, 750_000),
                     ("present", now, 500_000), ("future", now, 750_000)]
        for (name, reference, microseconds) in cases {
            let file = try groupedFile(name, in: root, bytes: 50_000_001, accessed: reference)
            let stamp = timeval(tv_sec: Int(reference.timeIntervalSince1970), tv_usec: Int32(microseconds))
            var times = [stamp, stamp]
            try #require(utimes(file.url.path, &times) == 0)
        }
        let report = try StorageReport.scan(root, now: now)
        let groups = LargeFileGrouping.access.groups(report.largest, scannedAt: now)
        #expect(groups.map(\.title) == ["1–2 weeks ago", "Last 7 Days", "After the scan time"])
        #expect(groups.map { $0.files.map(\.url.lastPathComponent) } ==
                [["old"], ["z-cutoff", "a-after", "present"], ["future"]])
        #expect(report.filtered(band: .all, age: .week).map(\.url.lastPathComponent) == ["old"])
        #expect(Set(report.filtered(band: .all, age: .recent).map(\.url.lastPathComponent)) ==
                ["z-cutoff", "a-after", "present"])
    }

    @Test func accessGroupsUseCalendarBoundariesAndKeepFutureReadingsSeparate() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 31, hour: 12)))
        let cutoffs: [LargeFileAge] = [.twoYears, .year, .halfYear, .quarter, .twoMonths, .month, .fortnight, .week]
        for (index, age) in cutoffs.enumerated() {
            let date = try #require(age.cutoff(now: now, calendar: calendar))
            _ = try groupedFile("at-\(index)", in: root, bytes: 1, accessed: date)
            _ = try groupedFile("before-\(index)", in: root, bytes: 1, accessed: date.addingTimeInterval(-1))
        }
        _ = try groupedFile("future", in: root, bytes: 1, accessed: now.addingTimeInterval(1))
        let report = try StorageReport.scan(root, now: now)
        let groups = LargeFileGrouping.access.groups(report.largest, scannedAt: now, calendar: calendar)
        try #require(groups.count == 10)
        for i in cutoffs.indices {
            #expect(groups[i].files.last?.url.lastPathComponent == "before-\(i)")
            #expect(groups[i + 1].files.first?.url.lastPathComponent == "at-\(i)")
        }
        #expect(groups[8].title == LargeFileAge.recent.rawValue)
        #expect(groups[9].title == "After the scan time")
        #expect(groups.flatMap(\.files).count == report.count)
    }

    @Test func groupingNeverIntroducesEmptyRowsOrResurrectsFilteredFiles() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = try reviewFixture(root).report
        for grouping in LargeFileGrouping.allCases {
            #expect(grouping.groups([], scannedAt: report.scannedAt).isEmpty)
            let one = Array(report.largest.prefix(1))
            let groups = grouping.groups(one, scannedAt: report.scannedAt)
            #expect(groups.count == 1)
            #expect(groups.flatMap(\.files) == one)
        }
    }

    @Test func groupSwitchKeepsTheSameCheckedPathsAndReviewsInDisplayOrder() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let older = try groupedFile("A.mov", in: root, bytes: 55_000_000, accessed: now.addingTimeInterval(-100))
        let newer = try groupedFile("B.txt", in: root, bytes: 120_000_000, accessed: now.addingTimeInterval(-60))
        _ = try groupedFile("Unselected.pdf", in: root, bytes: 200_000_000, accessed: now)
        let report = try StorageReport.scan(root, now: now)
        let olderRow = try #require(report.largest.first { $0.identity == older.identity })
        let newerRow = try #require(report.largest.first { $0.identity == newer.identity })
        let selected = Set([olderRow.id, newerRow.id])
        for grouping in LargeFileGrouping.allCases {
            let batch = try #require(LargeFileCleanup(report: report, filters: LargeFileFilters(),
                                                      selection: selected, grouping: grouping))
            #expect(Set(batch.items.map(\.id)) == selected)
            #expect(batch.items.map(\.id) == (grouping == .access ? [olderRow.id, newerRow.id] : [newerRow.id, olderRow.id]))
            #expect(batch.bytes == 175_000_000)
        }
    }

    @Test func equalAccessTimesUsePathOrderIndependentlyOfFileSize() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        _ = try groupedFile("A", in: root, bytes: 1, accessed: now)
        _ = try groupedFile("B", in: root, bytes: 2, accessed: now)
        let report = try StorageReport.scan(root, now: now)
        let groups = LargeFileGrouping.access.groups(report.largest, scannedAt: now)
        #expect(groups.flatMap(\.files).map(\.url.lastPathComponent) == ["A", "B"])
    }

    private func largeSamples(_ base: URL) throws -> (ComparisonFolders, [URL]) {
        let manager = FileManager.default
        let physical = InventoryItem.physicalSystemPath(base)
        let folders = ["North", "South"].map { physical.appendingPathComponent($0, isDirectory: true) }
        for folder in folders { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        let paths = folders.map { $0.appendingPathComponent("Shared.mov") }
        for (index, url) in paths.enumerated() {
            try Data([UInt8(index)]).write(to: url, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(80_000_000 + index))
        }
        return try (ComparisonFolders(Array(folders.reversed()) + [folders[1]]), paths)
    }

    @Test func multipleFoldersUseTheSameCutoffAndGlobalSizeOrder() throws {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let (folders, paths) = try largeSamples(base)
        let time = Date(timeIntervalSince1970: 1_720_000_000)
        let outside = base.appendingPathComponent("Outside.mov")
        try Data([0]).write(to: outside)
        let boundary = paths[0].deletingLastPathComponent().appendingPathComponent("Threshold")
        try Data([1]).write(to: boundary)
        let handle = try FileHandle(forWritingTo: boundary)
        try handle.truncate(atOffset: 50_000_000)
        try handle.close()
        try FileManager.default.createSymbolicLink(at: paths[1].deletingLastPathComponent().appendingPathComponent("link"),
                                                  withDestinationURL: outside)
        let report = try StorageReport.scan(in: folders, now: time)
        #expect(report.scannedAt == time && report.folders.items.count == 2)
        #expect(report.count == 3 && report.bytes == 210_000_001)
        #expect(report.largest.map(\.url) == Array(paths.reversed()))
        let selected = Set(paths)
        let batch = try #require(LargeFileCleanup(report: report, filters: LargeFileFilters(), selection: selected))
        #expect(batch.bytes == 160_000_001)
        for file in batch.items { #expect(try batch.checkedURL(for: file) == file.url) }
        let north = LargeFileFilters(query: "NORTH")
        #expect(report.files(matching: north).map(\.url) == [paths[0]])
        #expect(LargeFileCleanup(report: report, filters: north, selection: selected) == nil)
        #expect(LargeFileCleanup(report: report, filters: nil, selection: selected.union([outside])) == nil)
        #expect(throws: ComparisonFolders.Failure.invalid) { try StorageReport.scan(in: ComparisonFolders()) }
    }

    @MainActor @Test func multiFolderReviewBlocksReplacedRootEvenWhenFileIdentitySurvives() async throws {
        let base = try temporaryFolder()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: base) }
        let (folders, paths) = try largeSamples(base)
        let report = try StorageReport.scan(in: folders)
        let batch = try #require(LargeFileCleanup(report: report, filters: LargeFileFilters(), selection: Set(paths)))
        let oldRoot = paths[0].deletingLastPathComponent()
        let moved = base.appendingPathComponent("Previous", isDirectory: true)
        try manager.moveItem(at: oldRoot, to: moved)
        try manager.createDirectory(at: oldRoot, withIntermediateDirectories: false)
        try manager.moveItem(at: moved.appendingPathComponent("Shared.mov"), to: paths[0])
        let sameFile = try #require(batch.items.first { $0.url == paths[0] })
        try sameFile.verify(in: oldRoot, directory: false, unchanged: true)
        #expect(throws: ComparisonFolders.Failure.changed) { try batch.checkedURL(for: sameFile) }
        #expect(throws: ComparisonFolders.Failure.changed) { try StorageReport.scan(in: folders) }
        let outcome = await batch.move { _ in Issue.record("No file should move after a failed preflight.") }
        #expect(outcome.moved == 0 && outcome.skipped == 1 && outcome.failures.map(\.id) == [paths[0]])
    }

    @Test func cloudExclusionsUseAllocatedBlocksAndTheActualFolderName() {
        var info = stat()
        info.st_size = 92_000_000
        let ordinary = URL(fileURLWithPath: "/Samples/Local/OneDrive.mov")
        let drive = URL(fileURLWithPath: "/Samples/CloudStorage/OneDrive-Team/Video.mov")
        let box = URL(fileURLWithPath: "/Samples/Dropbox (Work)/Video.mov")
        #expect(StorageReport.isLocalFile(ordinary, info: info))
        #expect(StorageReport.isLocalFile(URL(fileURLWithPath: "/Samples/DropboxNotes/Video.mov"), info: info))
        info.st_blocks = 97_656
        #expect(!StorageReport.isLocalFile(drive, info: info))
        #expect(!StorageReport.isLocalFile(box, info: info))
        info.st_blocks += 1
        #expect(StorageReport.isLocalFile(drive, info: info))
        info.st_flags = UInt32(SF_DATALESS)
        #expect(!StorageReport.isLocalFile(ordinary, info: info))
        #expect(!StorageReport.isLocalFile(box, info: info))
    }

    @Test func cloudPlaceholderDoesNotInflateLargeFileTotals() throws {
        let base = try temporaryFolder()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: base) }
        let (_, files) = try largeSamples(base)
        let box = base.appendingPathComponent("Dropbox", isDirectory: true)
        try manager.moveItem(at: files[0].deletingLastPathComponent(), to: box)
        let report = try StorageReport.scan(in: ComparisonFolders([box, files[1].deletingLastPathComponent()]))
        #expect(report.cloudFilesSkipped == 1 && report.unreadable == 0)
        #expect(report.count == 1 && report.bytes == 80_000_001)
        #expect(report.largest.map(\.url) == [files[1]])
        #expect(try StorageReport.scan(base, limit: 0).bytes == 160_000_001)
    }

    @Test func restrictedSubdirectoryHasAPathAndDoesNotHideOtherFolders() throws {
        let base = try temporaryFolder()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: base) }
        let (folders, files) = try largeSamples(base)
        let denied = files[1].deletingLastPathComponent()
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let report = try StorageReport.scan(in: folders)
        #expect(report.firstDeniedPath?.path == denied.path && report.unreadable == 1)
        #expect(report.largest.map(\.url) == [files[0]])
    }

    @Test func cancelledMultiFolderScanReturnsNoPartialReviewAndRescanStartsClean() async throws {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let (folders, _) = try largeSamples(base)
        let scan = Task.detached {
            try StorageReport.scan(in: folders) { update in
                #expect(update.files == 0 && update.matches == 0)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await scan.value }
        #expect(try StorageReport.scan(in: folders).largest.count == 2)
    }
}
