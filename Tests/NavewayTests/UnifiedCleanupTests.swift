import Darwin
import Foundation
import Testing
@testable import Naveway

struct UnifiedCleanupTests {
    @MainActor @Test func confirmationGroupSelectionStaysInsideTheReviewedSet() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for file in ["one", "two", "excluded"] {
            _ = try make("Library/Logs/DiagnosticReports/\(file).ips", home: home)
        }
        _ = try make("Library/Caches/Google/Chrome/Default/Cache/data", home: home)
        let report = try UnifiedCleanup.scan(home: home)
        let logs = try #require(report.groups[.classified])
        let cache = try #require(report.groups[.browser]?.first)
        try #require(logs.count == 3)
        let ids = [logs[0].id, logs[1].id, cache.id]
        let review = UnifiedCleanup.Review(report: report, selecting: Set(ids))
        #expect(review.selection.map(\.id) == ids)
        review.toggleGroup(.classified)
        #expect(review.selection.map(\.id) == [cache.id])
        review.toggleGroup(.browser)
        #expect(review.selection.isEmpty)
        review.setIncluded(true, for: logs[0])
        review.toggleGroup(.classified)
        review.toggleGroup(.deviceUpdates)
        #expect(review.selection.map(\.id) == Array(ids.prefix(2)))
        review.toggleGroup(.browser)
        #expect(review.selection.map(\.id) == ids)
        #expect(!review.includes(logs[2]))
    }

    @MainActor @Test func blockedCleanupIdentifiesUntouchedRowsSeparatelyFromChangedFiles() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for file in ["one", "two", "three"] {
            _ = try make("Library/Logs/DiagnosticReports/\(file).ips", home: home)
        }
        let entries = try #require(UnifiedCleanup.scan(home: home).groups[.classified])
        try #require(entries.count == 3)
        try Data("changed".utf8).write(to: entries[1].id, options: .atomic)
        let result = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in Issue.record("Unexpected move") })
        #expect(result.items.map(\.url) == entries.map(\.id))
        #expect(result.requested == 3 && result.moved == 0 && result.skipped == 2 && !result.cancelled)
        #expect(result.failures.map(\.id) == [entries[1].id])
        guard case .notAttempted = result.items[0].status, case .failed = result.items[1].status,
              case .notAttempted = result.items[2].status else {
            Issue.record("Only the changed file should have a failure")
            return
        }
        #expect(entries.allSatisfy { FileManager.default.fileExists(atPath: $0.id.path) })
    }

    @MainActor @Test func cleanupDistinguishesSuccessfulMovesWithoutReceiptsFromFailures() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for file in ["one", "two", "three"] {
            _ = try make("Library/Logs/DiagnosticReports/\(file).ips", home: home)
        }
        let entries = try #require(UnifiedCleanup.scan(home: home).groups[.classified])
        try #require(entries.count == 3)
        let result = await UnifiedCleanup.move(entries, running: { [] }, trash: { url in
            if url == entries[1].id { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: url, to: home.appendingPathComponent(url.lastPathComponent))
        })
        #expect(result.items.map(\.url) == entries.map(\.id))
        #expect(result.moved == 2 && result.receipts.isEmpty && result.restored == 0)
        #expect(result.failures.map(\.id) == [entries[1].id])
        guard case .moved(nil) = result.items[0].status, case .failed = result.items[1].status,
              case .moved(nil) = result.items[2].status else {
            Issue.record("A missing receipt must not be mistaken for a skipped item")
            return
        }
    }

    @MainActor @Test func confirmationCannotExpandTheOriginalSelectionOrChangeItsOrder() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for filename in ["first", "second", "outside"] {
            _ = try make("Library/Logs/DiagnosticReports/\(filename).ips", home: home)
        }
        let all = try #require(UnifiedCleanup.scan(home: home).groups[.classified])
        try #require(all.count == 3)
        let original = [all[1], all[0]]
        let review = UnifiedCleanup.Review(entries: original)
        review.setIncluded(true, for: all[2])
        #expect(!review.includes(all[2]))
        for entry in original { review.setIncluded(false, for: entry) }
        #expect(review.selection.isEmpty)
        #expect(UnifiedCleanup.Measurement(review.selection).logicalFileBytes == 0)
        for entry in original.reversed() { review.setIncluded(true, for: entry) }
        #expect(review.selection.map(\.id) == original.map(\.id))
        review.setIncluded(false, for: original[0])
        #expect(UnifiedCleanup.Review(entries: original).selection.count == 2)
    }

    @MainActor @Test func confirmationCountsFolderContentsAndHardLinksOnlyOnce() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try make("Downloads/Set/nested/report", home: home, bytes: Data(repeating: 1, count: 57))
        try FileManager.default.linkItem(at: file, to: home.appendingPathComponent("Downloads/link"))
        _ = try make("Downloads/Set/other", home: home, bytes: Data([1, 2]))
        let entries = try #require(PersonalStorage.downloads.scan(home: home).groups[.downloads])
        let folder = try #require(entries.first { $0.isDirectory })
        let link = try #require(entries.first { !$0.isDirectory })
        let review = UnifiedCleanup.Review(entries: entries)
        #expect(folder.measuredFileCount == 2 && link.measuredFileCount == nil)
        #expect(UnifiedCleanup.Measurement(review.selection).logicalFileBytes == 59)
        review.setIncluded(false, for: folder)
        #expect(UnifiedCleanup.Measurement(review.selection).logicalFileBytes == 57)
        review.setIncluded(true, for: folder)
        review.setIncluded(false, for: link)
        #expect(UnifiedCleanup.Measurement(review.selection).logicalFileBytes == 59)
    }

    @MainActor @Test func confirmationKeepsUncheckedItemsAndRejectsReplacedSnapshots() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let keep = try make("Library/Logs/DiagnosticReports/keep.ips", home: home)
        let move = try make("Library/Logs/DiagnosticReports/move.ips", home: home, bytes: Data([2]))
        let entries = try #require(UnifiedCleanup.scan(home: home).groups[.classified])
        let review = UnifiedCleanup.Review(entries: entries)
        review.setIncluded(false, for: try #require(entries.first { $0.id == keep }))
        let destination = home.appendingPathComponent("recoverable.ips")
        let action: @Sendable (URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: destination) }
        let result = await UnifiedCleanup.move(review.selection, running: { [] }, trash: action)
        #expect(result.requested == 1 && result.moved == 1)
        #expect(try Data(contentsOf: keep) == Data([1]))
        #expect(try Data(contentsOf: destination) == Data([2]))
        try Data([3]).write(to: move)
        let replacement = try #require(UnifiedCleanup.scan(home: home).groups[.classified]?.first { $0.id == move })
        review.setIncluded(false, for: replacement)
        review.setIncluded(true, for: replacement)
        let blocked = await UnifiedCleanup.move(review.selection, running: { [] }, trash: { _ in Issue.record("Unexpected move") })
        #expect(blocked.moved == 0 && blocked.failures.map(\.id) == [move])
        #expect(try Data(contentsOf: move) == Data([3]))
    }

    @Test func displaysExactSizesWithoutDuplicatingSmallByteCountsOrOverflowing() {
        for locale in [Locale(identifier: "zh-Hans"), Locale(identifier: "en")] {
            let small = UnifiedCleanup.Measurement.formattedSize(999, locale: locale, exact: true)
            #expect(small.components(separatedBy: "999").count == 2)
            #expect(!small.contains("kB"))
            let bytes: Decimal = 123_456_789
            let summary = UnifiedCleanup.Measurement.formattedSize(bytes, locale: locale, exact: false)
            let detail = UnifiedCleanup.Measurement.formattedSize(bytes, locale: locale, exact: true)
            #expect(summary.contains("MB") && !summary.contains("123,456,789"))
            #expect(detail.contains(summary) && detail.contains("123,456,789"))
            let huge = Decimal(Int64.max) + 1
            #expect(UnifiedCleanup.Measurement.formattedSize(huge, locale: locale, exact: true) ==
                    huge.formatted(.number.locale(locale)) + " B")
        }
    }

    @Test func reviewDistinguishesAnUnmeasuredFolderFromAnEmptySelectionAndAnEmptyFile() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try make("Library/Caches/Google/Chrome/Default/Cache/data", home: home)
        _ = try make("Downloads/empty.txt", home: home, bytes: Data())
        let candidate = try #require(CleanupCandidate.browserCaches(home: home).first)
        let cache = UnifiedCleanup.Entry(source: .browser(candidate, nil), reason: candidate.category)
        let report = UnifiedCleanup(groups: [.browser: [cache]], unreadable: 0, limitedAppResults: false)
        #expect(cache.logicalFileBytes == nil)
        #expect(report.overview(selecting: [cache.id]).overall.selected.hasOnlyUnmeasuredFolders)
        #expect(!report.overview(selecting: []).overall.selected.hasOnlyUnmeasuredFolders)
        let downloads = try PersonalStorage.downloads.scan(home: home)
        let empty = try #require(downloads.groups[.downloads]?.first)
        #expect(empty.logicalFileBytes == 0)
        #expect(!downloads.overview(selecting: [empty.id]).overall.selected.hasOnlyUnmeasuredFolders)
    }

    @Test func reviewShowsScannedSizesPerRowWhileCountingHardLinksOnceInTotals() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try make("Downloads/one/report", home: home, bytes: Data(repeating: 8, count: 51))
        try FileManager.default.linkItem(at: file, to: home.appendingPathComponent("Downloads/same.txt"))
        let report = try PersonalStorage.downloads.scan(home: home)
        let items = try #require(report.groups[.downloads])
        let summary = report.overview(selecting: Set(items.map(\.id)))
        #expect(items.map(\.logicalFileBytes) == [51, 51])
        #expect(summary.categories.count == 1)
        #expect(summary.overall.selected.logicalFileBytes == 51)
        #expect(summary.overall.candidates == summary.categories[.downloads]?.candidates)
        try Data(repeating: 8, count: 95).write(to: file)
        #expect(items.map(\.logicalFileBytes) == [51, 51])
    }

    @Test func scansExistingSafeCategoriesWithoutIncludingPrivateData() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let diagnostic = try make("Library/Logs/DiagnosticReports/fixture.ips", home: home)
        let cache = try make("Library/Caches/Google/Chrome/Default/Cache/data", home: home).deletingLastPathComponent()
        let intermediate = try make("Library/Developer/Xcode/DerivedData/demo/Build/Intermediates.noindex/file.o", home: home)
        let sketch = try make("Library/Caches/com.bohemiancoding.sketch3/cache", home: home)
        _ = try make("Library/Application Support/Google/Chrome/Default/History", home: home)
        _ = try make("Library/Application Support/Google/Chrome/Default/Network/Cookies", home: home)
        _ = try make("Library/Developer/Xcode/Archives/2026-12-10/demo.xcarchive/Info.plist", home: home)
        _ = try make("Library/Mail/V10/Account/Inbox.mbox/Attachments/attachment.pdf", home: home)
        _ = try make("Library/Caches/com.bohemiancoding.sketch3/keep.sketch", home: home)
        _ = try make("Documents/personal.log.1", home: home)

        let report = try UnifiedCleanup.scan(home: home)
        #expect(report.groups.mapValues { $0.map(\.id.path) } == [
            .classified: [diagnostic.path],
            .browser: [cache.path],
            .xcode: [intermediate.path],
            .sketch: [sketch.path]
        ])
        #expect(report.groups[.browser]?.first?.isDirectory == true)
    }

    @Test func measuresCapturedFileBytesOnceWhileKeepingSeparateSelectableAliases() throws {
        let files = FileManager.default
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let diagnostic = try make("Library/Logs/DiagnosticReports/fixture.ips", home: home,
                                  bytes: Data(repeating: 1, count: 17))
        let relatedDiagnostic = diagnostic.deletingLastPathComponent().appendingPathComponent("second-path.ips")
        try files.linkItem(at: diagnostic, to: relatedDiagnostic)
        let sketchCache = home.appendingPathComponent("Library/Caches/com.bohemiancoding.sketch3", isDirectory: true)
        try files.createDirectory(at: sketchCache, withIntermediateDirectories: true)
        let sketchAlias = sketchCache.appendingPathComponent("third-path")
        try files.linkItem(at: diagnostic, to: sketchAlias)
        let cache = try make("Library/Caches/Google/Chrome/Default/Cache/data", home: home,
                             bytes: Data(repeating: 1, count: 200)).deletingLastPathComponent()
        _ = try make("Library/Developer/Xcode/DerivedData/sample/Build/Intermediates.noindex/fixture.o", home: home,
                     bytes: Data(repeating: 1, count: 35))
        let nonexistent = home.appendingPathComponent("Documents/unlisted")

        let report = try UnifiedCleanup.scan(home: home)
        let selectedPaths = Set([diagnostic, cache, sketchAlias].map(\.path))
        var ids = Set(report.groups.values.flatMap { $0 }.map(\.id).filter { selectedPaths.contains($0.path) })
        ids.insert(nonexistent)
        let overview = report.overview(selecting: ids)

        #expect(overview.overall.candidates.count == 5)
        #expect(overview.overall.candidates.logicalFileBytes == 252)
        #expect(overview.overall.candidates.unmeasuredDirectories == 0)
        #expect(overview.selection.map(\.id.path) == [diagnostic, cache, sketchAlias].map(\.path))
        #expect(overview.overall.selected.count == 3)
        #expect(overview.overall.selected.logicalFileBytes == 217)
        #expect(overview.overall.selected.unmeasuredDirectories == 0)
        let classified = try #require(overview.categories[.classified])
        #expect(classified.candidates.count == 2 && classified.candidates.logicalFileBytes == 17)
        #expect(classified.selected.count == 1 && classified.selected.logicalFileBytes == 17)
        let browser = try #require(overview.categories[.browser])
        #expect(browser.selected.logicalFileBytes == 200 && browser.selected.unmeasuredDirectories == 0)
        let sketchID = try #require(overview.selection.first { $0.id.path == sketchAlias.path }?.id)
        #expect(report.overview(selecting: [sketchID]).overall.selected.logicalFileBytes == 17)

        let handle = try FileHandle(forWritingTo: diagnostic)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 1, count: 10))
        try handle.close()
        #expect(report.overview(selecting: ids).overall.selected.logicalFileBytes == 217)
        #expect(try UnifiedCleanup.scan(home: home).overview(selecting: ids).overall.selected.logicalFileBytes == 227)
    }

    @Test func browserReviewAndUnifiedScanMeasureTheSameCachesWithoutCrossingIntoPrivateData() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let profile = "Library/Application Support/Google/Chrome/Default/"
        let cache = try make("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/f", home: home, bytes: Data(count: 19))
        let other = try make(profile + "Code Cache/js/file", home: home, bytes: Data(count: 11))
        try fm.linkItem(at: cache, to: other.deletingLastPathComponent().appendingPathComponent("same"))
        let outside = try make("Documents/Unrelated", home: home, bytes: Data(count: 5000))
        try fm.createSymbolicLink(at: cache.deletingLastPathComponent().appendingPathComponent("link"), withDestinationURL: outside)
        _ = try make(profile + "Sessions/Session_1", home: home, bytes: Data(count: 9))
        _ = try make(profile + "History", home: home, bytes: Data(count: 8))

        for report in try [UnifiedCleanup.scan(home: home), BrowserProfileCleanup.caches.scan(home: home)] {
            let entries = try #require(report.groups[.browser])
            #expect(entries.compactMap(\.logicalFileBytes).sorted() == [19, 30])
            #expect(report.overview(selecting: []).selection.isEmpty && report.groups[.browserPrivacy] == nil)
            let selected = report.overview(selecting: Set(entries.map(\.id))).overall.selected
            #expect(selected.count == 2 && selected.logicalFileBytes == 30 && selected.unmeasuredDirectories == 0)
        }
        let privacy = try BrowserProfileCleanup.privacy.scan(home: home)
        #expect(privacy.groups[.browser] == nil)
        #expect(privacy.groups[.browserPrivacy]?.compactMap(\.logicalFileBytes).sorted() == [8, 9])
        #expect(privacy.overview(selecting: []).selection.isEmpty)
    }

    @MainActor @Test func nestedReplacementBlocksTheReviewedBrowserBatchEvenWhenTheFolderIsUnchanged() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let child = try make("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/file", home: home)
        _ = try make("Library/Logs/DiagnosticReports/other.ips", home: home)
        let report = try UnifiedCleanup.scan(home: home)
        let cache = try #require(report.groups[.browser]?.first)
        let other = try #require(report.groups[.classified]?.first)
        try Data([7]).write(to: child, options: .atomic)
        let current = try #require(InventoryItem(url: cache.id, directory: true))
        #expect(cache.item.matchesVersion(of: current))
        let result = await UnifiedCleanup.move([other, cache], running: { [] }, trash: { _ in Issue.record("Unexpected move") })
        #expect(result.moved == 0 && result.failures.map(\.id) == [cache.id])
        #expect(try Data(contentsOf: child) == Data([7]))
    }

    @MainActor @Test func browserReviewKeepsSidecarsAndUnmeasurableFoldersOutOfTheSelection() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let history = try make("Library/Application Support/Google/Chrome/Default/History", home: home)
        let snapshot = try BrowserProfileCleanup.privacy.scan(home: home)
        let database = try #require(snapshot.groups[.browserPrivacy]?.first)
        let f = try make("Library/Caches/Google/Chrome/Default/Cache/data", home: home)
        let pipe = f.deletingLastPathComponent().appendingPathComponent("pipe")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        for scan in try [BrowserProfileCleanup.caches.scan(home: home), UnifiedCleanup.scan(home: home)] {
            #expect(scan.groups[.browser] == nil && scan.finderItems.map(\.id.path) == [f.deletingLastPathComponent().path])
            #expect(scan.overview(selecting: Set(scan.finderItems.map(\.id))).selection.isEmpty)
        }
        for sidecar in CleanupCandidate.databaseSidecars(history) {
            try Data([3]).write(to: sidecar)
            let report = try BrowserProfileCleanup.privacy.scan(home: home)
            #expect(report.groups.isEmpty && report.finderItems.map(\.id) == [history])
            #expect(report.finderItems.first?.reason == CleanupCandidate.sidecarWarning)
            let blocked = await UnifiedCleanup.move([database], running: { [] }, trash: { _ in Issue.record("Database split") })
            #expect(blocked.moved == 0 && blocked.failures.map(\.id) == [history])
            try FileManager.default.removeItem(at: sidecar)
        }
        #expect(try Data(contentsOf: history) == Data([1]))
    }

    @MainActor @Test func browserReviewRechecksTheNextDirectoryAfterEachMoveAndBlocksNewHelpers() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let profile = "Library/Application Support/Google/Chrome/Default/"
        let history = try make(profile + "History", home: home)
        let session = try make(profile + "Local Storage/leveldb/key", home: home)
        let report = try BrowserProfileCleanup.privacy.scan(home: home)
        let entries = try #require(report.groups[.browserPrivacy])
        let folder = try #require(entries.first(where: { $0.isDirectory }))
        let database = try #require(entries.first(where: { !$0.isDirectory }))
        var calls = 0
        let blocked = await UnifiedCleanup.move([folder], running: {
            calls += 1
            return calls == 1 ? [] : ["com.google.Chrome.helper.renderer"]
        }, trash: { _ in Issue.record("Move while running") })
        #expect(blocked.moved == 0 && blocked.failures.map(\.id) == [folder.id])
        let staged = home.appendingPathComponent("staged")
        let partial = await UnifiedCleanup.move([database, folder], running: { [] }, trash: { url in
            try FileManager.default.moveItem(at: url, to: staged)
            try Data([1, 2, 3]).write(to: session)
        })
        #expect(partial.moved == 1 && partial.failures.map(\.id) == [folder.id])
        try FileManager.default.moveItem(at: staged, to: history)
        #expect(try Data(contentsOf: session) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: history) == Data([1]))
    }

    @MainActor
    @Test func aChangedCandidateOrRunningBrowserBlocksTheEntireSelection() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let diagnostic = try make("Library/Logs/DiagnosticReports/first.ips", home: home)
        let changed = try make("Library/Logs/DiagnosticReports/second.ips", home: home)
        let cache = try make("Library/Caches/Google/Chrome/Default/Cache/data", home: home).deletingLastPathComponent()
        let report = try UnifiedCleanup.scan(home: home)
        let first = try #require(report.groups[.classified]?.first { $0.id.path == diagnostic.path })
        let second = try #require(report.groups[.classified]?.first { $0.id.path == changed.path })
        let browser = try #require(report.groups[.browser]?.first)
        try Data("replacement".utf8).write(to: changed, options: .atomic)

        let fixtureTrash = home.appendingPathComponent("fixture-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureTrash, withIntermediateDirectories: true)
        let result = await UnifiedCleanup.move([first, second, browser], running: { ["com.google.Chrome.helper.renderer"] }, trash: {
            try FileManager.default.moveItem(at: $0, to: fixtureTrash.appendingPathComponent($0.lastPathComponent))
        })

        #expect(result.requested == 3 && result.moved == 0)
        #expect(Set(result.failures.map(\.id.path)) == [changed.path, cache.path])
        #expect(FileManager.default.fileExists(atPath: diagnostic.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixtureTrash.path).isEmpty)
    }

    @MainActor
    @Test func movesOnlyConfirmedFixturesAndKeepsThemRecoverable() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let selected = try make("Library/Logs/DiagnosticReports/selected.ips", home: home)
        let untouched = try make("Library/Logs/DiagnosticReports/untouched.ips", home: home)
        let report = try UnifiedCleanup.scan(home: home)
        let entry = try #require(report.groups[.classified]?.first { $0.id.path == selected.path })
        let staged = home.appendingPathComponent("recoverable.ips")

        let result = await UnifiedCleanup.move([entry], running: { [] }, trash: {
            try FileManager.default.moveItem(at: $0, to: staged)
        })

        #expect(result.requested == 1 && result.moved == 1 && result.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: untouched.path))
        #expect(!FileManager.default.fileExists(atPath: selected.path))
        try FileManager.default.moveItem(at: staged, to: selected)
        #expect(FileManager.default.fileExists(atPath: selected.path))
    }

    @MainActor
    @Test func requiresXcodeToBeClosedBeforeMovingSelectedDeviceReports() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let selected = try make("Library/Developer/Xcode/iOS Device Logs/Fixture/Old.ips", home: home)
        let unselected = try make("Library/Developer/Xcode/DeviceLogs/Fixture/Other.crash", home: home)
        let report = try UnifiedCleanup.scan(home: home)
        let entry = try #require(report.groups[.xcode]?.first { $0.id.path == selected.path })
        let staged = home.appendingPathComponent("recoverable.ips")
        let move: @Sendable (URL) throws -> Void = { url in
            try FileManager.default.moveItem(at: url, to: staged)
        }

        let blocked = await UnifiedCleanup.move([entry], running: { ["com.apple.dt.Xcode"] }, xcodeBuildProbe: { false }, trash: move)
        #expect(blocked.requested == 1 && blocked.moved == 0)
        #expect(blocked.failures.map(\.id.path) == [selected.path])
        #expect(FileManager.default.fileExists(atPath: selected.path))

        let completed = await UnifiedCleanup.move([entry], running: { [] }, xcodeBuildProbe: { false }, trash: move)
        #expect(completed.moved == 1 && completed.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: unselected.path))
        try FileManager.default.moveItem(at: staged, to: selected)
        #expect(FileManager.default.fileExists(atPath: selected.path))
    }

    @MainActor
    @Test func rechecksVSCodeHelpersBeforeMovingTheConfirmedCacheFixture() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let commit = String(repeating: "a", count: 40)
        let digest = String(repeating: "b", count: 32)
        let selected = try make("Library/Application Support/Code/CachedData/\(commit)/main-\(digest).code", home: home)
        let unselected = try make("Library/Application Support/Code - Insiders/CachedData/\(commit)/main-\(digest).code", home: home)
        let report = try UnifiedCleanup.scan(home: home)
        let entry = try #require(report.groups[.classified]?.first { $0.id.path == selected.path })
        let staged = home.appendingPathComponent("recoverable.code")
        let move: @Sendable (URL) throws -> Void = { url in
            try FileManager.default.moveItem(at: url, to: staged)
        }
        var rechecks = 0
        let blocked = await UnifiedCleanup.move([entry], running: {
            rechecks += 1
            return rechecks > 1 ? ["com.microsoft.VSCode.helper.renderer"] : []
        }, trash: move)
        #expect(rechecks == 2 && blocked.moved == 0 && blocked.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: selected.path))

        let completed = await UnifiedCleanup.move([entry], running: { ["com.microsoft.VSCodeInsiders"] }, trash: move)
        #expect(completed.moved == 1 && completed.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: unselected.path))
        try FileManager.default.moveItem(at: staged, to: selected)
        #expect(try Data(contentsOf: selected) == Data([1]))
    }

    private func fixtureHome() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    }

    private func make(_ relative: String, home: URL, bytes: Data = Data([1])) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        return url
    }
}
