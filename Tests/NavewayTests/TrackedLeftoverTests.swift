import Foundation
import Testing
import UserNotifications
@testable import Naveway

struct TrackedLeftoverTests {
    @Test func removalWaitsForTheAppAndItsHelpersAndReportsTheLastExitOnlyOnce() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "org.example.fixture", helper = "Org.Example.Fixture.Helper.Renderer"
        let app = try app("Example.app", in: root)
        var history = InstallHistory()
        var check = AppRemovalCheck()
        let first = try AppRootScan.read(roots: [root])
        history.record(first)
        #expect(check.update(scan: first, history: history, running: [helper], registered: { _ in [] }).isEmpty)
        #expect(check.waitingForExit.isEmpty)
        try FileManager.default.removeItem(at: app)
        let current = try AppRootScan.read(roots: [root])
        let other = "org.example.fixture.unrelated"
        #expect(check.update(scan: current, history: history, running: [id, helper, other], registered: { _ in [] }).isEmpty)
        #expect(check.waitingForExit == [id, helper])
        #expect(check.update(scan: current, history: history, running: [helper, other], registered: { _ in [] }).isEmpty)
        #expect(check.waitingForExit == [helper])
        #expect(check.update(scan: current, history: history, running: [other], registered: { _ in [] }) == [id])
        #expect(check.waitingForExit.isEmpty)
        #expect(check.update(scan: current, history: history, running: [], registered: { _ in [] }).isEmpty)
    }

    @Test func reinstallationBeforeTheLastExitClearsAnyDeferredRemoval() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try app("Old.app", in: root)
        let installed = try AppRootScan.read(roots: [root])
        var history = InstallHistory()
        history.record(installed)
        var check = AppRemovalCheck()
        _ = check.update(scan: installed, history: history, running: [], registered: { _ in [] })
        try FileManager.default.removeItem(at: first)
        let removed = try AppRootScan.read(roots: [root])
        #expect(check.update(scan: removed, history: history, running: ["ORG.EXAMPLE.FIXTURE"], registered: { _ in [] }).isEmpty)
        #expect(check.waitingForExit.count == 1)
        _ = try app("Renamed.app", in: root)
        let reinstalled = try AppRootScan.read(roots: [root])
        #expect(check.update(scan: reinstalled, history: history, running: [], registered: { _ in [] }).isEmpty)
        #expect(check.waitingForExit.isEmpty)
    }

    @Test func deferredRemovalStillRequiresAccessibleRootsAndNoOtherRegisteredCopy() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Apps")
        let original = try app("Original.app", in: root)
        let another = try app("Other.app", in: home)
        let installed = try AppRootScan.read(roots: [root])
        var history = InstallHistory()
        history.record(installed)
        let id = "org.example.fixture"
        var check = AppRemovalCheck()
        _ = check.update(scan: installed, history: history, running: [], registered: { _ in [] })
        try FileManager.default.removeItem(at: original)
        let current = try AppRootScan.read(roots: [root])
        #expect(check.update(scan: current, history: history, running: [id], registered: { _ in [] }).isEmpty)
        #expect(check.update(scan: AppRootScan(incomplete: [root.path]), history: history,
                             running: [], registered: { _ in [] }).isEmpty)
        #expect(check.update(scan: current, history: history, running: [], registered: { _ in [another] }).isEmpty)
        try FileManager.default.removeItem(at: another)
        #expect(check.update(scan: current, history: history, running: [], registered: { _ in [another] }) == [id])
        var afterRestart = AppRemovalCheck()
        #expect(afterRestart.update(scan: current, history: history, running: [], registered: { _ in [] }).isEmpty)
    }

    @Test func removalNoticeUsesOnlySortedUniqueBundleIdentifiers() {
        let filter = LeftoverReviewFilter(["org.Example.Beta", "org.example.Alpha", "Org.Example.Beta", "../bad",
                                           "com.Apple.Excluded", "GROUP.example.Shared"])
        let request = AppRemovalNotification.request(filter, title: "Review app leftovers")
        #expect(request.identifier == "naveway.leftovers")
        #expect(request.content.title == "Review app leftovers")
        #expect(request.content.body == "org.example.alpha, org.example.beta")
        #expect(request.content.userInfo.count == 1)
        let identifiers = AppRemovalNotification.identifiers(in: request.content)
        #expect(identifiers == ["org.example.alpha", "org.example.beta"])
        #expect(NavewayNotificationRoute(identifier: request.identifier, removedApps: identifiers) == .appLeftovers(filter))
    }

    @Test @MainActor func removedAppNoticeOpensReviewOnLaunchAndIgnoresDismissal() {
        let notifications = NavewayNotifications()
        var routes: [NavewayNotificationRoute] = []
        let id = AppRemovalNotification.identifier
        notifications.handleResponse(identifier: id, actionIdentifier: UNNotificationDefaultActionIdentifier,
                                     removedApps: ["org.example.One"])
        notifications.handleResponse(identifier: id, actionIdentifier: UNNotificationDismissActionIdentifier)
        notifications.setRouteHandler { routes.append($0) }
        notifications.setRouteHandler { routes.append($0) }
        #expect(routes == [.appLeftovers(LeftoverReviewFilter(["org.example.one"]))])
        notifications.handleResponse(identifier: id, actionIdentifier: UNNotificationDefaultActionIdentifier)
        #expect(routes.last == .appLeftovers(LeftoverReviewFilter()))
        #expect(routes.count == 2)
        #expect(NavewayNotificationRoute(identifier: id + ".fake") == nil)
        #expect(NavewayNotificationRoute(identifier: id, removedApps: ["../org.example"]) == nil)
    }

    @Test func removalNoticeMatchesExactIdentifiersWithinTheCurrentSearch() {
        let filter = LeftoverReviewFilter(["org.example.One", "org.example.two"])
        let groups = ["org.example.ONE", "org.example.one.extra", "org.Example.Two"].map {
            OrphanedAppDataGroup(bundleID: $0, items: [])
        }
        #expect(groups.filter { filter.matches($0, search: "") }.map(\.id) == ["org.example.one", "org.example.two"])
        #expect(groups.filter { filter.matches($0, search: "TWO") }.map(\.id) == ["org.example.two"])
        #expect(groups.allSatisfy { LeftoverReviewFilter().matches($0, search: "") })
    }

    @Test func reopeningFromAnOldRemovalNoticeCannotOfferTheReinstalledAppsData() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Apps")
        let id = "org.example.Fixture"
        let data = home.appendingPathComponent("Library/Caches").appendingPathComponent(id)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let filter = LeftoverReviewFilter([id])
        let earlier = try OrphanedAppDataCatalog.scan(home: home, installedIDs: [])
        #expect(earlier.groups.filter { filter.matches($0, search: "") }.count == 1)
        _ = try app("Reinstalled.app", in: root, id: id)
        let current = try AppRootScan.read(roots: [root])
        let after = try OrphanedAppDataCatalog.scan(home: home, installedIDs: Set(current.apps.keys))
        #expect(after.groups.filter { filter.matches($0, search: "") }.isEmpty)
        #expect(FileManager.default.fileExists(atPath: data.path))
    }

    @MainActor @Test func restartingAWatchWithdrawsOnlyTheSupersededRequestBeforeReusingItsID() async throws {
        var steps: [String] = []
        var reply: CheckedContinuation<Void, Never>?
        let delivery = ReviewNotificationDelivery(submit: { request in
            steps.append(request.content.title)
            if request.content.title == "Old" { await withCheckedContinuation { reply = $0 } }
        }, withdraw: { steps.append("Withdraw " + $0) })
        defer { reply?.resume() }
        let filter = LeftoverReviewFilter(["org.example.qa"])
        let old = Task { try await delivery.post(AppRemovalNotification.request(filter, title: "Old")) }
        for _ in 0..<100 where reply == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(reply != nil)
        delivery.invalidate()
        let new = Task { try await delivery.post(AppRemovalNotification.request(filter, title: "New")) }
        await Task.yield()
        #expect(steps == ["Old"])
        reply?.resume()
        reply = nil
        try await old.value
        try await new.value
        #expect(steps == ["Old", "Withdraw " + AppRemovalNotification.identifier, "New"])
    }

    @MainActor @Test func disablingFolderMonitoringIgnoresLateDeliveryFailure() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "org.example.qa-" + UUID().uuidString.lowercased()
        let sample = try app("Monitored.app", in: root, id: id)
        var pending: CheckedContinuation<Void, Never>?
        let tracker = AppFootprintTracker(isolatedRoot: root) { request in
            #expect(AppRemovalNotification.identifiers(in: request.content) == [id])
            await withCheckedContinuation { pending = $0 }
            throw CocoaError(.fileWriteUnknown)
        }
        defer { pending?.resume(); tracker.setWatching(false) }
        tracker.setWatching(true)
        for _ in 0..<150 where tracker.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(tracker.history.known[id]?.count == 1)
        try FileManager.default.removeItem(at: sample)
        tracker.refresh()
        for _ in 0..<150 where pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let reply = try #require(pending)
        tracker.setWatching(false)
        pending = nil
        reply.resume()
        for _ in 0..<150 where tracker.busy { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!tracker.busy && !tracker.watching)
        if case .failure = tracker.notice { Issue.record("A disabled watch published its delivery error") }
    }

    private func folder() throws -> URL {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    private func app(_ name: String, in root: URL, id: String = "org.example.Fixture", type: String = "APPL") throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":id,"CFBundlePackageType":type],
                                                      format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return url
    }

    @Test func systemInventoryDoesNotBlockIndependentRemovalOrAuthorizeAppleCleanup() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Apps")
        let legacy = try app("Camera.app", in: root, id: "com.apple.Image_Capture")
        let xpc = try app("Service.app", in: root, id: "com.apple.Passwords", type: "XPC!")
        let userApp = try app("Sample.app", in: root)
        let report = try AppRootScan.read(roots: [root])
        #expect(report.incomplete.isEmpty)
        #expect(report.apps["com.apple.image_capture"]?.first?.bundleID == "com.apple.Image_Capture")
        #expect(report.apps["com.apple.passwords"]?.count == 1)
        #expect(AppRootScan.bundleID(at: legacy) == nil && AppRootScan.bundleID(at: xpc) == nil)
        #expect(!CleanupCandidate.validBundleID("com.apple.Image_Capture"))
        var history = InstallHistory()
        history.record(report)
        #expect(Array(history.known.keys) == ["org.example.fixture"])
        try FileManager.default.moveItem(at: userApp, to: base.appendingPathComponent("Aside"))
        let removed = try AppRootScan.read(roots: [root])
        #expect(history.status(for: "org.example.fixture", scan: removed, registered: [], running: []) == .removed)
    }

    @Test func deniedContentsCannotGenerateARemovalAndRecoveryKeepsTheReceipt() throws {
        let root = try folder(), sample = try app("Protected.app", in: root)
        let contents = sample.appendingPathComponent("Contents")
        let files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: contents.path)
            try? files.removeItem(at: root)
        }
        var history = InstallHistory(), monitor = AppRemovalCheck()
        let original = try AppRootScan.read(roots: [root])
        history.record(original)
        #expect(monitor.update(scan: original, history: history, running: [], registered: { _ in [] }).isEmpty)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: contents.path)
        let denied = try AppRootScan.read(roots: [root])
        #expect(denied.incomplete == [root.path] && denied.firstDeniedPath?.path == contents.path)
        #expect(history.status(for: "org.example.fixture", scan: denied, registered: [], running: []) == .incomplete)
        #expect(monitor.update(scan: denied, history: history, running: [], registered: { _ in [] }).isEmpty)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: contents.path)
        let readable = try AppRootScan.read(roots: [root])
        #expect(readable.incomplete.isEmpty && readable.firstDeniedPath == nil)
        #expect(monitor.update(scan: readable, history: history, running: [], registered: { _ in [] }).isEmpty)
        try files.removeItem(at: sample)
        let empty = try AppRootScan.read(roots: [root])
        #expect(monitor.update(scan: empty, history: history, running: [], registered: { _ in [] }) == ["org.example.fixture"])
        #expect(monitor.update(scan: empty, history: history, running: [], registered: { _ in [] }).isEmpty)
    }

    @Test func optionalRootOnlyIgnoresAnActuallyAbsentFolder() throws {
        let base = try folder(), parent = base.appendingPathComponent("Container")
        let root = parent.appendingPathComponent("Applications")
        let files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            try? files.removeItem(at: base)
        }
        func read() throws -> AppRootScan { try AppRootScan.read(roots: [root], optionalMissing: [root.path]) }
        #expect(try read().incomplete.isEmpty)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: parent.path)
        let denied = try read()
        #expect(denied.incomplete == [root.path])
        #expect(denied.firstDeniedPath?.path == root.path)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        #expect(try read().incomplete.isEmpty)
        try files.removeItem(at: root)
        try Data([1]).write(to: root)
        #expect(try read().incomplete == [root.path])
        #expect(try read().firstDeniedPath == nil)
    }

    @Test func missingAndMalformedMetadataDoNotImplyMissingBundleOrPermissionDenial() throws {
        let root = try folder(), sample = try app("Damaged.app", in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = sample.appendingPathComponent("Contents/Info.plist")
        var history = InstallHistory()
        let initial = try AppRootScan.read(roots: [root])
        history.record(initial)
        try FileManager.default.removeItem(at: plist)
        for bytes in [Data(), Data([0xfe, 0xaa])] {
            if !bytes.isEmpty { try bytes.write(to: plist) }
            let scan = try AppRootScan.read(roots: [root])
            #expect(scan.incomplete == [root.path] && scan.firstDeniedPath == nil)
            #expect(history.status(for: "org.example.fixture", scan: scan, registered: [], running: []) == .incomplete)
        }
    }

    @Test func deniedRegisteredCopyProtectsDataUntilThePathIsActuallyGone() throws {
        let base = try folder(), root = base.appendingPathComponent("Apps")
        let files = FileManager.default, id = "org.example.fixture"
        let sample = try app("Example.app", in: root)
        let copy = base.appendingPathComponent("External.app")
        let plist = copy.appendingPathComponent("Contents/Info.plist")
        defer {
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
            try? files.removeItem(at: base)
        }
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        try files.moveItem(at: sample, to: copy)
        let empty = try AppRootScan.read(roots: [root])
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: plist.path)
        let scope = AppDataScope(bundleID: id, selectedBundle: nil)
        #expect(history.status(for: id, scan: empty, registered: [copy], running: []) == .incomplete)
        #expect(scope.protectedInstallations(registeredURLs: [copy], searchRoots: []).map(\.path) == [copy.path])
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
        #expect(history.status(for: id, scan: empty, registered: [copy], running: []) == .installed)
        try files.removeItem(at: copy)
        #expect(history.status(for: id, scan: empty, registered: [copy], running: []) == .removed)
        #expect(scope.protectedInstallations(registeredURLs: [copy], searchRoots: []).isEmpty)
    }

    @Test func inaccessibleReinstallationAfterReviewCannotReachTrash() throws {
        let base = try folder(), root = base.appendingPathComponent("Apps")
        let sample = try app("Known.app", in: root)
        let contents = sample.appendingPathComponent("Contents"), files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: contents.path)
            try? files.removeItem(at: base)
        }
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        try files.removeItem(at: sample)
        let cache = base.appendingPathComponent("Library/Caches/org.example.Fixture")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        let report = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let group = try #require(report.groups.first)
        let review = try ReviewedLeftover(try #require(group.items.first))
        let stale = try AppRootScan.read(roots: [root])
        _ = try app("Known.app", in: root)
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: contents.path)
        var invoked = false
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(review, history: history, scan: stale, registered: [], running: []) { _ in invoked = true }
        }
        #expect(!invoked && files.fileExists(atPath: cache.path))
    }

    @Test func libraryBucketDenialReportsItsFolderAndLeavesOtherBucketsReadable() throws {
        let home = try folder(), caches = home.appendingPathComponent("Library/Caches")
        let prefs = home.appendingPathComponent("Library/Preferences")
        let files = FileManager.default
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caches.path)
            try? files.removeItem(at: home)
        }
        try files.createDirectory(at: caches.appendingPathComponent("org.example.Cache"), withIntermediateDirectories: true)
        try files.createDirectory(at: prefs, withIntermediateDirectories: true)
        try Data([1]).write(to: prefs.appendingPathComponent("org.example.Settings.plist"))
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: caches.path)
        let report = try OrphanedAppDataCatalog.scan(home: home, installedIDs: [])
        #expect(report.firstDeniedPath?.path == caches.path && report.unreadableFolders == 1)
        #expect(report.groups.map(\.id) == ["org.example.settings"])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caches.path)
        let restored = try OrphanedAppDataCatalog.scan(home: home, installedIDs: [])
        #expect(restored.firstDeniedPath == nil && restored.unreadableFolders == 0)
        #expect(restored.groups.count == 2)
    }

    @Test func unreadableOrUnexpectedApplicationMetadataStillBlocksRemoval() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Apps")
        let sample = try app("Example.app", in: root)
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        try FileManager.default.moveItem(at: sample, to: base.appendingPathComponent("Aside"))
        for (id, type) in [("org.example.Fixture", "XPC!"), ("com.apple.bad/name", "APPL"), ("com.apple.other", "OTHER")] {
            let unexpected = try app("Unexpected.app", in: root, id: id, type: type)
            let report = try AppRootScan.read(roots: [root])
            #expect(!report.incomplete.isEmpty)
            #expect(history.status(for: "org.example.fixture", scan: report, registered: [], running: []) == .incomplete)
            try FileManager.default.removeItem(at: unexpected)
        }
    }

    @Test func keepsRenamedNestedDuplicatesAndRestoredInstallationsProtected() throws {
        let base = try folder(), one = base.appendingPathComponent("A"), two = base.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: base) }
        let a = try app("Tools/First.app", in: one), b = try app("Arbitrary Name.app", in: two)
        let roots = [one,two], id = "ORG.example.fixture"
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: roots))
        let saved = try JSONEncoder().encode(history)
        history = try JSONDecoder().decode(InstallHistory.self, from: saved)
        func status(_ registered: [URL] = []) throws -> InstallHistory.Status {
            history.status(for: id, scan: try AppRootScan.read(roots: roots), registered: registered, running: [])
        }
        try FileManager.default.removeItem(at: a)
        #expect(try status() == .installed)
        let renamed = two.appendingPathComponent("OtherName.app")
        try FileManager.default.moveItem(at: b, to: renamed)
        #expect(try status() == .installed)
        let external = base.appendingPathComponent("Elsewhere.app")
        try FileManager.default.moveItem(at: renamed, to: external)
        #expect(try status([external]) == .installed)
        #expect(try status() == .removed)
        try FileManager.default.moveItem(at: external, to: a)
        #expect(try status() == .installed)
    }

    @Test func untrackedUnavailableAndReplacedRootsCannotQualify() throws {
        let base = try folder(), root = base.appendingPathComponent("External")
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try app("Tracked.app", in: root)
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        let id = "org.example.fixture"
        try FileManager.default.moveItem(at: root, to: base.appendingPathComponent("offline"))
        let missing = try AppRootScan.read(roots: [root])
        #expect(history.status(for: id, scan: missing, registered: [], running: []) == .incomplete)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let replacement = try AppRootScan.read(roots: [root])
        #expect(history.status(for: id, scan: replacement, registered: [], running: []) == .incomplete)
        #expect(history.status(for: "org.example.Unknown", scan: replacement, registered: [], running: []) == .untracked)
        #expect(history.status(for: id, scan: replacement, registered: [], running: ["org.example.Fixture.helper.renderer"]) == .installed)
    }

    @Test func replacingTheRootAfterScanningCannotConfirmAnUninstall() throws {
        let base = try folder(), root = base.appendingPathComponent("Apps")
        defer { try? FileManager.default.removeItem(at: base) }
        let app = try app("Example.app", in: root)
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        try FileManager.default.removeItem(at: app)
        let scan = try AppRootScan.read(roots: [root])
        #expect(history.status(for: "org.example.fixture", scan: scan, registered: [], running: []) == .removed)
        try FileManager.default.moveItem(at: root, to: base.appendingPathComponent("Offline"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        #expect(history.status(for: "org.example.fixture", scan: scan, registered: [], running: []) == .incomplete)
    }

    @Test func aliasIntoAnUntrackedVolumeNeverBecomesRemovalEvidence() throws {
        let base = try folder(), apps = base.appendingPathComponent("Apps")
        let external = base.appendingPathComponent("External")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let real = try app("Moved.app", in: external)
        let alias = apps.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        var history = InstallHistory()
        let initial = try AppRootScan.read(roots: [apps])
        history.record(initial)
        #expect(history.status(for: "org.example.fixture", scan: initial, registered: [], running: []) == .installed)
        try FileManager.default.removeItem(at: alias)
        #expect(history.status(for: "org.example.fixture", scan: try AppRootScan.read(roots: [apps]), registered: [], running: []) == .untracked)
    }

    @MainActor @Test func leftoverFinderReviewRejectsARedirectedCacheEvenIfTheTargetIsOriginal() throws {
        let base = try folder()
        let files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let cache = base.appendingPathComponent("Library/Caches/org.example.Fixture")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data([8,4,2]).write(to: cache.appendingPathComponent("object"))
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let item = try #require(catalog.groups.first?.items.first?.item)
        var revealed = [String]()
        let select: ([URL]) -> Void = { revealed += $0.map(\.path) }
        try FinderNavigation.reveal(item, using: select)
        let original = base.appendingPathComponent("preserved")
        try files.moveItem(at: cache, to: original)
        try files.createSymbolicLink(at: cache, withDestinationURL: original)
        #expect(throws: CocoaError.self) { try FinderNavigation.reveal(item, using: select) }
        #expect(revealed == [cache.path])
        #expect(try Data(contentsOf: original.appendingPathComponent("object")) == Data([8,4,2]))
    }

    @Test func reevaluatesRemovalAtActionTimeAndAllowsPutBackOfTheExactItem() throws {
        let base = try folder(), root = base.appendingPathComponent("Apps")
        defer { try? FileManager.default.removeItem(at: base) }
        let bundle = try app("One.app", in: root)
        var history = InstallHistory()
        let installed = try AppRootScan.read(roots: [root])
        history.record(installed)
        try FileManager.default.removeItem(at: bundle)
        let cache = base.appendingPathComponent("Library/Caches/org.example.Fixture")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let data = cache.appendingPathComponent("object")
        try Data([8,4,2]).write(to: data)
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let group = try #require(catalog.groups.first), candidate = try #require(group.items.first)
        let removed = try AppRootScan.read(roots: [root])
        let review = try ReviewedLeftover(candidate)
        let testTrash = base.appendingPathComponent("recoverable-fixture")
        func stage(_ url: URL) throws { try FileManager.default.moveItem(at: url, to: testTrash) }
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(review, history: history, scan: installed, registered: [], running: [], move: stage)
        }
        try group.moveRecordedItem(review, history: history, scan: removed, registered: [], running: [], move: stage)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        try FileManager.default.moveItem(at: testTrash, to: cache)
        #expect(try Data(contentsOf: data) == Data([8,4,2]))
        try FileManager.default.moveItem(at: cache, to: testTrash)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(review, history: history, scan: removed, registered: [], running: [], move: stage)
        }
    }

    @Test func refusesNestedLeftoverChangesAndRequiresAFreshReview() throws {
        let base = try folder()
        let files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let root = base.appendingPathComponent("Applications")
        let bundle = try app("Sample.app", in: root)
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        try files.moveItem(at: bundle, to: base.appendingPathComponent("Aside"))
        let scan = try AppRootScan.read(roots: [root])
        let nested = base.appendingPathComponent("Library/Caches/org.example.Fixture/Profiles/One")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        let data = nested.appendingPathComponent("settings")
        try Data("before".utf8).write(to: data)
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let group = try #require(catalog.groups.first)
        let file = try #require(group.items.first)
        let original = try ReviewedLeftover(file)
        try Data("after!".utf8).write(to: data, options: .atomic)
        var moved: [URL] = []
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(original, history: history, scan: scan, registered: [], running: []) { moved.append($0) }
        }
        #expect(moved.isEmpty)
        let updated = try ReviewedLeftover(file)
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(updated, history: history, scan: scan, registered: [], running: ["org.example.fixture.helper"]) {
                moved.append($0)
            }
        }
        #expect(moved.isEmpty)
        try group.moveRecordedItem(updated, history: history, scan: scan, registered: [], running: []) { moved.append($0) }
        #expect(moved == [file.id])
        #expect(try Data(contentsOf: data) == Data("after!".utf8))
    }

    @Test func leftoverStorageCountsHardLinksOnceAndDoesNotFollowASymbolicLink() throws {
        let base = try folder()
        let files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let cache = base.appendingPathComponent("Library/Caches/org.example.Fixture")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        let source = cache.appendingPathComponent("payload")
        let outside = base.appendingPathComponent("private")
        try Data(repeating: 109, count: 8000).write(to: source)
        try files.linkItem(at: source, to: cache.appendingPathComponent("copy"))
        try Data(repeating: 65, count: 200_000).write(to: outside)
        try files.createSymbolicLink(at: cache.appendingPathComponent("link"), withDestinationURL: outside)
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let item = try #require(catalog.groups.first?.items.first)
        let review = try ReviewedLeftover(item)
        var directory = stat(), document = stat()
        #expect(lstat(cache.path, &directory) == 0)
        #expect(lstat(source.path, &document) == 0)
        #expect(review.logicalBytes == 8000)
        #expect(review.allocatedBytes == Decimal(Int64(directory.st_blocks + document.st_blocks)) * 512)
        try Data("outside".utf8).write(to: outside, options: .atomic)
        try review.verifyReady()
    }

    @Test func stalePreferencesReviewRejectsAnInPlaceEditWithRestoredTime() throws {
        let base = try folder(), files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let root = base.appendingPathComponent("Library/Preferences")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("org.example.Fixture.plist")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try Data("hello".utf8).write(to: url)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let item = try #require(catalog.groups.first?.items.first)
        let review = try ReviewedLeftover(item)
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data("there".utf8))
        try file.close()
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        #expect(throws: CocoaError.self) { try review.verifyReady() }
        #expect(throws: CocoaError.self) { try ReviewedLeftover(item) }
        let updated = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        try ReviewedLeftover(#require(updated.groups.first?.items.first)).verifyReady()
    }

    @Test func aReplacedPreferencesFileInvalidatesTheReviewedSize() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = root.appendingPathComponent("org.example.Fixture.plist")
        try Data("hello".utf8).write(to: data)
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let item = try #require(catalog.groups.first?.items.first)
        let review = try ReviewedLeftover(item)
        #expect(review.logicalBytes == 5)
        try review.verifyReady()
        try Data("there".utf8).write(to: data, options: .atomic)
        #expect(throws: CocoaError.self) { try review.verifyReady() }
        #expect(throws: CocoaError.self) { try ReviewedLeftover(item) }
    }

    @Test func rulesMatchOnlyOldRebuildableCacheAndRotatedDiagnostics() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        func file(_ name: String, days: Double = 30, bytes: Data = Data([1])) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-days*86400)], ofItemAtPath: url.path)
            return url
        }
        let jet = try file("Library/Logs/JetBrains/GoLand2026.1/idea.log.1")
        _ = try file("Library/Logs/JetBrains/GoLand2026.1/idea.log")
        _ = try file("Library/Logs/JetBrains/GoLand2026.1/idea.log.2", days: 1)
        _ = try file("Library/Caches/JetBrains/GoLand2026.1/LocalHistory/photos.jpg")
        let code = try writeArchiveFixture("Library/Application Support/Code/CachedExtensionVSIXs/vendor.theme-1.2.0",
                                           home: root, members: ["extension.vsixmanifest", "extension/package.json"])
        try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-30 * 86400)], ofItemAtPath: code.path)
        _ = try file("Library/Application Support/Code/CachedExtensionVSIXs/vendor.thing-1.0.0")
        _ = try file("Library/Application Support/Code/User/History/source.ts")
        let logs = try file("Library/Application Support/Code/logs/20261201T101530/main.log")
        _ = try file("Library/Application Support/Code/logs/latest/main.log")
        let hash = String(repeating: "a", count: 64)
        let build = try file("Library/Caches/go-build/aa/\(hash)-d")
        _ = try file("Library/Caches/go-build/fa/\(hash)-d")
        _ = try file("Pictures/20261201T101530/main.log")
        let report = try AppJunkRules.scan(home: root, now: now)
        let items = report.groups.values.flatMap { $0 }
        #expect(Set(items.map(\.id)) == Set([jet,code,logs,build]))
        let cached = try #require(items.first { $0.id == code })
        #expect(throws: CocoaError.self) { try cached.verifyAppsClosed(["com.microsoft.VSCode.helper.renderer"]) }
        try cached.verifyAppsClosed(["com.microsoft.VSCodeInsiders"])
    }
}
