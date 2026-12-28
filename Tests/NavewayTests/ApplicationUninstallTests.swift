import Foundation
import Testing
@testable import Naveway

struct ApplicationUninstallTests {
    private let identifier = "com.example.fixture-uninstall"

    @MainActor @Test func uninstallReviewRevealsOnlyTheScannedBundleAndData() throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let applications = home.appendingPathComponent("Applications")
        let bundle = applications.appendingPathComponent("Example.app")
        try writeBundle(at: bundle, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        var revealed = [String]()
        let select: ([URL]) -> Void = { revealed += $0.map(\.standardizedFileURL.path) }
        let expected = [cache, bundle].map(\.standardizedFileURL.path)
        for entry in plan.entries { try FinderNavigation.reveal(entry.item, using: select) }
        #expect(revealed == expected)
        try files.moveItem(at: bundle, to: home.appendingPathComponent("previous"))
        try writeBundle(at: bundle, identifier: identifier)
        try files.moveItem(at: cache, to: home.appendingPathComponent("previous-cache"))
        _ = try writeCache(home: home, name: identifier)
        for entry in plan.entries {
            #expect(throws: CocoaError.self) { try FinderNavigation.reveal(entry.item, using: select) }
        }
        #expect(revealed == expected)
    }

    @MainActor
    @Test func anotherCopyBlocksAssociatedDataButAllowsAnIndependentBundleChoice() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let applications = home.appendingPathComponent("Applications")
        let copies = home.appendingPathComponent("Copies")
        let bundle = applications.appendingPathComponent("Example.app")
        let other = copies.appendingPathComponent("Example Copy.app")
        try writeBundle(at: bundle, identifier: identifier)
        try writeBundle(at: other, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let unrelated = try writeCache(home: home, name: identifier + ".other")
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let scanState = state(roots: [applications, copies])

        #expect(plan.selection([]).isEmpty)
        #expect(plan.entries.map { $0.id.resolvingSymlinksInPath().path }
            == [cache, bundle].map { $0.resolvingSymlinksInPath().path })
        #expect(plan.protectedDataLocations(scanState).map(\.path) == [other.path])
        let staged = home.appendingPathComponent("Recoverable.app")
        let all = try plan.review(Set(plan.entries.map(\.id)))
        let failure = await all.move(liveState: { scanState }) {
            try FileManager.default.moveItem(at: $0, to: staged)
        }
        #expect(failure.moved == 0 && failure.failures.map(\.id.path) == [cache.path])
        #expect(FileManager.default.fileExists(atPath: bundle.path))

        let bundleOnly = try plan.review(Set(plan.entries.filter { !$0.isAppData }.map(\.id)))
        let moved = await bundleOnly.move(liveState: { scanState }) {
            try FileManager.default.moveItem(at: $0, to: staged)
        }
        #expect(moved.moved == 1 && moved.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cache.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        try FileManager.default.moveItem(at: staged, to: bundle)
    }

    @MainActor
    @Test func refusesRunningAppsAndAChangedBundleIdentifier() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let applications = home.appendingPathComponent("Applications")
        let bundle = applications.appendingPathComponent("Example.app")
        try writeBundle(at: bundle, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let selected = Set(plan.entries.map(\.id))
        let staged = home.appendingPathComponent("Unexpected Move")
        let reviewed = try plan.review(selected)
        let running = await reviewed.move(liveState: { state(roots: [applications], running: [identifier + ".helper.renderer"]) }) {
            try FileManager.default.moveItem(at: $0, to: staged)
        }
        #expect(running.moved == 0 && running.failures.count == 2)

        try writeBundle(at: bundle, identifier: identifier + ".changed")
        let changed = await reviewed.move(liveState: { state(roots: [applications]) }) {
            try FileManager.default.moveItem(at: $0, to: staged)
        }
        #expect(changed.moved == 0 && changed.failures.count == 2)
        #expect(FileManager.default.fileExists(atPath: cache.path))
        #expect(FileManager.default.fileExists(atPath: bundle.path))
    }

    @MainActor
    @Test func confirmedDataAndBundleMoveToRecoverableLocations() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let applications = home.appendingPathComponent("Applications")
        let bundle = applications.appendingPathComponent("Example.app")
        try writeBundle(at: bundle, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let tray = home.appendingPathComponent("Fixture Trash")
        try FileManager.default.createDirectory(at: tray, withIntermediateDirectories: true)
        let stored = tray.appendingPathComponent(bundle.lastPathComponent)
        let reviewed = try plan.review(Set(plan.entries.map(\.id)))
        let result = await reviewed.move(liveState: { state(roots: [applications]) }) { url in
            try FileManager.default.moveItem(at: url, to: tray.appendingPathComponent(url.lastPathComponent))
        }

        #expect(result.moved == 2 && result.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: bundle.path))
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        try FileManager.default.moveItem(at: stored, to: bundle)
        try FileManager.default.moveItem(at: tray.appendingPathComponent(cache.lastPathComponent), to: cache)
        #expect(FileManager.default.fileExists(atPath: bundle.path))
        #expect(FileManager.default.fileExists(atPath: cache.path))
    }

    @MainActor
    @Test func changedNestedDataBlocksTheWholeConfirmedUninstall() async throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let applications = home.appendingPathComponent("Applications")
        let bundle = applications.appendingPathComponent("Example.app")
        try writeBundle(at: bundle, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let nested = cache.appendingPathComponent("Profile", isDirectory: true)
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        let data = nested.appendingPathComponent("session")
        try Data("before".utf8).write(to: data)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let review = try plan.review(Set(plan.entries.map(\.id)))
        try Data("after!".utf8).write(to: data, options: .atomic)
        let outcome = await review.move(liveState: { state(roots: [applications]) }) { _ in
            Issue.record("A changed installation reached Trash")
        }
        #expect(outcome.moved == 0 && outcome.requested == 2)
        #expect(outcome.failures.map(\.id.path) == [cache.path])
        #expect(try Data(contentsOf: data) == Data("after!".utf8))
        #expect(files.fileExists(atPath: bundle.path))
    }

    @MainActor
    @Test func changedBundleResourceAfterConfirmationProtectsItsAssociatedFiles() async throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let applications = home.appendingPathComponent("Applications")
        let bundle = applications.appendingPathComponent("Example.app")
        try writeBundle(at: bundle, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let review = try plan.review(Set(plan.entries.map(\.id)))
        try Data([2]).write(to: bundle.appendingPathComponent("Contents/new-resource"))
        let outcome = await review.move(liveState: { state(roots: [applications]) }) { _ in
            Issue.record("A changed application reached Trash")
        }
        #expect(outcome.moved == 0 && outcome.failures.map(\.id.path) == [app.file.url.path])
        #expect(files.fileExists(atPath: cache.path))
    }

    @Test func uninstallSizesCountHardLinksOnceAndIgnoreLinkTargetsAndUncheckedData() throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let applications = home.appendingPathComponent("Applications")
        let bundle = applications.appendingPathComponent("Example.app")
        try writeBundle(at: bundle, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let payload = cache.appendingPathComponent("fixture")
        try files.linkItem(at: payload, to: bundle.appendingPathComponent("Contents/shared"))
        let outside = home.appendingPathComponent("Outside")
        try Data(repeating: 5, count: 6500).write(to: outside)
        try files.createSymbolicLink(at: cache.appendingPathComponent("link"), withDestinationURL: outside)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let review = try plan.review(Set(plan.entries.map(\.id)))
        let plist = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        #expect(review.logicalBytes == Decimal(plist.count + 1))
        let cacheEntry = try #require(plan.entries.first { $0.isAppData })
        #expect(review.size(of: cacheEntry) == 1)
        let one = try plan.review([cacheEntry.id])
        #expect(one.logicalBytes == 1 && one.entries.count == 1)
        #expect(throws: CocoaError.self) { try plan.review([]) }
        #expect(throws: CocoaError.self) { try plan.review([outside]) }
        #expect(try Data(contentsOf: outside).count == 6500)
    }

    @Test func blocksDataIfARecordedInstallationIsOffline() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let applications = home.appendingPathComponent("Applications")
        let offline = home.appendingPathComponent("Offline Volume")
        let other = offline.appendingPathComponent("Example Copy.app")
        try writeBundle(at: applications.appendingPathComponent("Example.app"), identifier: identifier)
        _ = try writeCache(home: home, name: identifier)
        let app = try #require(InstalledApp.discover(in: [applications]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let recorded = InstallationReceipt(bundleID: identifier, bundlePath: other.path, rootPath: offline.path,
                                           rootDevice: 1, rootInode: 1)
        #expect(plan.protectedDataLocations(state(roots: [applications], recorded: [recorded])).map(\.path) == [other.path])
    }

    @Test func nestedCopiesProtectSharedDataInBothReviews() throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Applications")
        let selected = root.appendingPathComponent("Selected.app")
        let copy = root.appendingPathComponent("Tools/More/Copy.app")
        try writeBundle(at: selected, identifier: identifier)
        let app = try #require(InstalledApp.discover(in: [root]).first)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: selected)
        let plan = try ApplicationUninstall(app: app, home: home)
        try writeBundle(at: copy, identifier: identifier.uppercased())
        try files.createSymbolicLink(at: root.appendingPathComponent("Alias.app"), withDestinationURL: selected)
        let scan = state(roots: [root])
        #expect(scope.protection(scan).locations.map(\.path) == [copy.path])
        #expect(plan.protectedDataLocations(scan).map(\.path) == [copy.path])
        try files.removeItem(at: copy)
        #expect(scope.protection(scan).locations.isEmpty)
        #expect(plan.protectedDataLocations(scan).isEmpty)
    }

    @Test func unreadableNestedLocationBlocksDataReviewUntilRescanned() throws {
        let home = fixtureHome()
        let files = FileManager.default
        let root = home.appendingPathComponent("Applications")
        let selected = root.appendingPathComponent("Selected.app")
        let nested = root.appendingPathComponent("Tools")
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path)
            try? files.removeItem(at: home)
        }
        try writeBundle(at: selected, identifier: identifier)
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        let cache = try writeCache(home: home, name: identifier)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: selected)
        let scan = state(roots: [root])
        let items = scope.candidates(home: home)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: nested.path)
        let protection = scope.protection(scan)
        let denied = try #require(protection.deniedFolder)
        #expect(InventoryItem.physicalSystemPath(denied).path == InventoryItem.physicalSystemPath(nested).path)
        #expect(protection.unreadable == 1 && !protection.locations.isEmpty)
        #expect(throws: CocoaError.self) { try scope.review(items, home: home, state: scan) }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path)
        let review = try scope.review(items, home: home, state: scan)
        #expect(review.items.map(\.id.path) == [cache.path])
    }

    @Test func externalSelectionChecksOnlySiblingsAndExplicitLocations() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("External")
        let selected = root.appendingPathComponent("Selected.app")
        let hiddenCopy = root.appendingPathComponent("Tools/Copy.app")
        let sibling = root.appendingPathComponent("Sibling.app")
        try writeBundle(at: selected, identifier: identifier)
        try writeBundle(at: hiddenCopy, identifier: identifier)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: selected)
        #expect(scope.protection(state(roots: [])).locations.isEmpty)
        #expect(scope.protectedInstallations(registeredURLs: [hiddenCopy], searchRoots: []).map(\.path) == [hiddenCopy.path])
        try writeBundle(at: sibling, identifier: identifier)
        #expect(scope.protection(state(roots: [])).locations.map(\.path) == [sibling.path])
    }

    @MainActor @Test func directDataReviewRechecksNestedContentsBeforeAnyMove() async throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let cache = try writeCache(home: home, name: identifier)
        let session = cache.appendingPathComponent("Profile/session")
        try files.createDirectory(at: session.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: session)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: nil)
        let scan = state(roots: [])
        let review = try scope.review(scope.candidates(home: home), home: home, state: scan)
        #expect(review.items.first?.logicalBytes == 2)
        try Data([2]).write(to: session, options: .atomic)
        let result = await review.move(liveState: { scan }) { _ in Issue.record("Changed data reached Trash") }
        #expect(result.moved == 0 && result.failures.map(\.id.path) == [cache.path])
        #expect(try Data(contentsOf: session) == Data([2]))
    }

    @MainActor @Test func directDataReviewRechecksNewInstallationsAndRunningPaths() async throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Applications")
        let selected = root.appendingPathComponent("Selected.app")
        let second = root.appendingPathComponent("Tools/Second.app")
        try writeBundle(at: selected, identifier: identifier)
        let cache = try writeCache(home: home, name: identifier)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: selected)
        let scan = state(roots: [root])
        let review = try scope.review(scope.candidates(home: home), home: home, state: scan)
        try writeBundle(at: second, identifier: identifier)
        let blocked = await review.move(liveState: { scan }) { _ in Issue.record("Shared data reached Trash") }
        #expect(blocked.moved == 0 && blocked.failures.map(\.id.path) == [cache.path])
        try files.removeItem(at: second)
        var calls = 0
        let launched = await review.move(liveState: {
            calls += 1
            return calls == 1 ? scan : .init(runningIDs: [], runningPaths: [selected], registered: [], searchRoots: [root], recorded: [])
        }) { _ in Issue.record("Running app data reached Trash") }
        #expect(calls == 2 && launched.moved == 0 && launched.failures.count == 1)
        #expect(files.fileExists(atPath: cache.path))
    }

    @MainActor @Test func directReviewOnlyMovesExactSelectionsAndPreservesRecoverableContents() async throws {
        let home = fixtureHome()
        let files = FileManager.default
        defer { try? files.removeItem(at: home) }
        let cache = try writeCache(home: home, name: identifier)
        let unrelated = try writeCache(home: home, name: identifier + ".other")
        let prefs = home.appendingPathComponent("Library/Preferences/\(identifier).plist")
        try files.createDirectory(at: prefs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([2, 3]).write(to: prefs)
        let tray = home.appendingPathComponent("Recovery")
        try files.createDirectory(at: tray, withIntermediateDirectories: true)
        let scan = state(roots: [])
        let scope = AppDataScope(bundleID: identifier, selectedBundle: nil)
        let entries = scope.candidates(home: home)
        let other = CleanupCandidate.appData(bundleID: identifier + ".other", home: home)
        #expect(throws: CocoaError.self) { try scope.review([], home: home, state: scan) }
        #expect(throws: CocoaError.self) { try scope.review(entries + entries, home: home, state: scan) }
        #expect(throws: CocoaError.self) { try scope.review(other, home: home, state: scan) }
        let review = try scope.review(entries, home: home, state: scan)
        #expect(review.items.map(\.logicalBytes) == [1, 2])
        let result = await review.move(liveState: { scan }) { url in
            try FileManager.default.moveItem(at: url, to: tray.appendingPathComponent(url.lastPathComponent))
        }
        #expect(result.moved == 2 && result.failures.isEmpty)
        for url in [cache, prefs] {
            try files.moveItem(at: tray.appendingPathComponent(url.lastPathComponent), to: url)
        }
        #expect(try Data(contentsOf: prefs) == Data([2, 3]))
        #expect(try Data(contentsOf: cache.appendingPathComponent("fixture")) == Data([1]))
        #expect(files.fileExists(atPath: unrelated.path))
    }

    @Test func dataScanSeparatesMissingInaccessibleAndReadablePaths() throws {
        let files = FileManager.default
        let home = fixtureHome()
        let root = home.appendingPathComponent("Library/Preferences")
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? files.removeItem(at: home)
        }
        let scope = AppDataScope(bundleID: identifier, selectedBundle: nil)
        let missing = scope.scan(home: home)
        #expect(missing.candidates.isEmpty && missing.unreadable == 0 && missing.deniedFolder == nil)
        let cache = try writeCache(home: home, name: identifier)
        let prefs = try writePreferences(home: home)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        let partial = scope.scan(home: home)
        #expect(partial.candidates.map(\.id.path) == [cache.path])
        #expect(partial.unreadable == 1 && partial.deniedFolder?.path == root.path)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let restored = scope.scan(home: home)
        #expect(restored.candidates.map(\.id.path) == [cache.path, prefs.path])
        #expect(restored.unreadable == 0 && restored.deniedFolder == nil)
    }

    @Test func unreadableLeafEntriesAreExcludedFromDirectAndUninstallReviews() throws {
        let home = fixtureHome()
        let files = FileManager.default
        let root = home.appendingPathComponent("Applications")
        let selected = root.appendingPathComponent("Selected.app")
        defer { try? files.removeItem(at: home) }
        try writeBundle(at: selected, identifier: identifier)
        let app = try #require(InstalledApp.discover(in: [root]).first)
        let prefs = try writePreferences(home: home)
        let cache = try writeCache(home: home, name: identifier)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cache.path) }
        let scope = AppDataScope(bundleID: identifier, selectedBundle: selected)
        let previous = scope.candidates(home: home)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: cache.path)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: prefs.path)
        let scan = scope.scan(home: home)
        #expect(scan.unreadable == 2 && scan.deniedFolder?.path == cache.path)
        #expect(scan.candidates.isEmpty)
        let plan = try ApplicationUninstall(app: app, home: home)
        #expect(plan.dataScan.unreadable == 2)
        #expect(plan.entries.map(\.item.identity) == [app.file.identity])
        #expect(plan.entries.allSatisfy { !$0.isAppData })
        #expect(throws: CocoaError.self) { try scope.review(previous, home: home, state: state(roots: [root])) }
        #expect(throws: CocoaError.self) { try plan.review([prefs]) }
        #expect(try plan.review([app.file.url]).entries.count == 1)
    }

    @MainActor @Test func permissionLossAfterConfirmationBlocksEntireDirectBatch() async throws {
        let files = FileManager.default
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let cache = try writeCache(home: home, name: identifier)
        let prefs = try writePreferences(home: home)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: nil)
        let scan = state(roots: [])
        let review = try scope.review(scope.candidates(home: home), home: home, state: scan)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: prefs.path)
        let result = await review.move(liveState: { scan }) { _ in Issue.record("Permission loss reached Trash") }
        #expect(result.failures.map(\.id.path) == [prefs.path] && result.moved == 0 && result.skipped == 1)
        #expect(try Data(contentsOf: cache.appendingPathComponent("fixture")) == Data([1]))
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: prefs.path)
        #expect(try Data(contentsOf: prefs) == Data([3, 4]))
    }

    @MainActor @Test func unreadablePreferencesPreventConfirmedUninstallFromMovingTheBundle() async throws {
        let files = FileManager.default
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Applications")
        let selected = root.appendingPathComponent("Selected.app")
        try writeBundle(at: selected, identifier: identifier)
        let prefs = try writePreferences(home: home)
        let app = try #require(InstalledApp.discover(in: [root]).first)
        let plan = try ApplicationUninstall(app: app, home: home)
        let selection = Set(plan.entries.map(\.id))
        let review = try plan.review(selection)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: prefs.path)
        #expect(throws: CocoaError.self) { try plan.review(selection) }
        let result = await review.move(liveState: { state(roots: [root]) }) { _ in Issue.record("Unverified uninstall") }
        #expect(result.requested == 2 && result.moved == 0 && result.failures.map(\.id.path) == [prefs.path])
        #expect(files.fileExists(atPath: selected.path))
    }

    @Test func unreadableLeftoverFilesAreExcludedEvenWhenParentIsAccessible() throws {
        let files = FileManager.default
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let cache = try writeCache(home: home, name: identifier)
        let prefs = try writePreferences(home: home)
        let previous = try OrphanedAppDataCatalog.scan(home: home, installedIDs: [])
        let prefItem = try #require(previous.groups.first?.items.first { $0.id.path == prefs.path })
        let review = try ReviewedLeftover(prefItem)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: prefs.path)
        #expect(throws: CocoaError.self) { try review.verifyReady() }
        #expect(throws: CocoaError.self) { try ReviewedLeftover(prefItem) }
        let partial = try OrphanedAppDataCatalog.scan(home: home, installedIDs: [])
        #expect(partial.unreadableFolders == 1 && partial.firstDeniedPath?.path == prefs.deletingLastPathComponent().path)
        #expect(partial.groups.first?.items.map(\.id.path) == [cache.path])
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: prefs.path)
        let restored = try OrphanedAppDataCatalog.scan(home: home, installedIDs: [])
        #expect(restored.unreadableFolders == 0 && restored.groups.first?.items.count == 2)
    }

    @Test func nestedDataFailureGivesTheDeniedFolderAndIgnoresUnrelatedErrors() throws {
        let home = fixtureHome()
        let files = FileManager.default
        let cache = try writeCache(home: home, name: identifier)
        let folder = cache.appendingPathComponent("Private")
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? files.removeItem(at: home)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("fixture"))
        let scope = AppDataScope(bundleID: identifier, selectedBundle: nil)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        do {
            _ = try scope.review(scope.candidates(home: home), home: home, state: state(roots: []))
            Issue.record("An unreadable child should prevent confirmation")
        } catch {
            let denied = try #require(AppDataScan.deniedLocation(error))
            #expect(InventoryItem.physicalSystemPath(denied).path == InventoryItem.physicalSystemPath(folder).path)
        }
        #expect(AppDataScan.deniedLocation(CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: folder.path])) == nil)
    }

    private func writePreferences(home: URL) throws -> URL {
        let root = home.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent(identifier + ".plist")
        try Data([3, 4]).write(to: file)
        return file
    }

    private func state(roots: [URL], running: [String] = [], recorded: [InstallationReceipt] = []) -> ApplicationUninstall.LiveState {
        .init(runningIDs: running, runningPaths: [], registered: [], searchRoots: roots, recorded: recorded)
    }

    private func fixtureHome() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    }

    private func writeBundle(at url: URL, identifier: String) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let metadata = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        let data = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private func writeCache(home: URL, name: String) throws -> URL {
        let cache = home.appendingPathComponent("Library/Caches").appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data([1]).write(to: cache.appendingPathComponent("fixture"))
        return cache
    }
}
