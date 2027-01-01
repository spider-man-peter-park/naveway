import CoreGraphics
import Darwin
import Foundation
import Testing
import UserNotifications
@testable import Naveway

struct DiskMapTests {
    private struct Fixture {
        let base: URL
        let root: URL

        init() throws {
            base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
            root = base.appendingPathComponent("selected")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func file(_ name: String, bytes: Int, in folder: URL? = nil) throws -> URL {
            let url = (folder ?? root).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0) }).write(to: url)
            return url
        }

        func blocks(_ url: URL) throws -> Int64 {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            return Int64(info.st_blocks) * 512
        }

        func clean() { try? FileManager.default.removeItem(at: base) }
    }

    @Test func trashReviewUsesOnlyTheHomeTrashAndNeverFollowsLinksOrCountsFilesTwice() throws {
        let f = try Fixture()
        defer { f.clean() }
        let scope = DiskMapScope.homeTrash(home: f.root)
        let trash = try #require(scope.trashFolder)
        let file = try f.file("Photos/.draft", bytes: 119, in: trash)
        let other = try f.file("unrelated", bytes: 2000)
        try FileManager.default.linkItem(at: file, to: trash.appendingPathComponent("copy"))
        try FileManager.default.createSymbolicLink(at: trash.appendingPathComponent("shortcut"), withDestinationURL: other)
        let before = try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted()
        let report = try scope.scan(f.root, includeMountedVolumes: true)
        #expect(report.root == trash && report.nodes[0].logical == 119)
        #expect(report.progress.files == 1 && report.progress.hardLinks == 1 && report.progress.symlinks == 1)
        #expect(!report.nodes.contains { $0.name == "unrelated" })
        let index = try #require(report.nodes.first { $0.name == ".draft" }?.id)
        #expect(try report.finderSelectionURL(for: index).path == file.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted() == before)
        #expect(try Data(contentsOf: file).count == 119)
    }

    @Test func trashReviewDistinguishesMissingOrRedirectedTrashFromAnEmptyFolder() throws {
        let f = try Fixture()
        defer { f.clean() }
        let scope = DiskMapScope.homeTrash(home: f.root)
        let trash = try #require(scope.trashFolder)
        #expect(throws: DiskMapScope.TrashError.unavailable) { try scope.scan(trash, includeMountedVolumes: false) }
        #expect(!FileManager.default.fileExists(atPath: trash.path))
        try FileManager.default.createSymbolicLink(at: trash, withDestinationURL: f.base)
        #expect(throws: DiskMapScope.TrashError.unavailable) { try scope.scan(trash, includeMountedVolumes: false) }
        try FileManager.default.removeItem(at: trash)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let report = try scope.scan(trash, includeMountedVolumes: false)
        #expect(report.progress.unreadable == 0 && report.nodes[0].children.isEmpty)
    }

    @Test func trashReviewRejectsAReplacedFolderBeforePublishingTheScan() throws {
        let f = try Fixture()
        defer { f.clean() }
        let scope = DiskMapScope.homeTrash(home: f.root)
        let trash = try #require(scope.trashFolder)
        let moved = f.root.appendingPathComponent("moved")
        _ = try f.file("receipt", bytes: 52, in: trash)
        #expect(throws: DiskMapScope.TrashError.changed) {
            try scope.scan(trash, includeMountedVolumes: false) { progress in
                if progress.files == 1 {
                    try? FileManager.default.moveItem(at: trash, to: moved)
                    try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
                }
            }
        }
        #expect(try Data(contentsOf: moved.appendingPathComponent("receipt")).count == 52)
    }

    @Test func aggregatesNestedHiddenAndSparseFilesUsingActualAllocatedBlocks() throws {
        let f = try Fixture()
        defer { f.clean() }
        let a = try f.file("album/photos/a.png", bytes: 18_000)
        let b = try f.file("album/.thumbnail", bytes: 4_100)
        let sparse = try f.file("sparse.bin", bytes: 0)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: 12_000_000)
        try handle.close()
        let report = try DiskMapScanner.scan(f.root)
        let album = try #require(report.nodes.first { $0.name == "album" })
        let photos = try #require(report.nodes.first { $0.name == "photos" })
        let ap = try #require(report.nodes.first { $0.name == "a.png" })
        #expect(report.nodes[0].fileCount == 3 && report.progress.files == 3)
        #expect(report.nodes[0].logical == 12_022_100)
        #expect(report.nodes[0].allocated == (try f.blocks(a) + f.blocks(b) + f.blocks(sparse)))
        #expect(album.allocated == (try f.blocks(a) + f.blocks(b)))
        #expect(photos.parent == album.id && ap.parent == photos.id)
        #expect(report.url(for: ap.id).path == a.path)
        #expect(report.nodes[0].children.contains(album.id))
        #expect(report.progress.allocated == report.nodes[0].allocated)
    }

    @Test func chargesHardLinksOnceAndNeverTraversesOutsideOrCycles() throws {
        let f = try Fixture()
        defer { f.clean() }
        let trueFile = try f.file("sub/source.jpg", bytes: 24_000)
        try FileManager.default.linkItem(at: trueFile, to: f.root.appendingPathComponent("duplicate-link.jpg"))
        let outside = try f.file("outside/secret", bytes: 33_000, in: f.base)
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("to-outside"), withDestinationURL: outside.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("to-parent"), withDestinationURL: f.root)
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("link-to-file"), withDestinationURL: outside)
        let report = try DiskMapScanner.scan(f.root)
        #expect(report.nodes[0].logical == 24_000 && report.progress.files == 1)
        #expect(report.nodes[0].allocated == (try f.blocks(trueFile)))
        #expect(report.progress.hardLinks == 1 && report.progress.symlinks == 3)
        #expect(report.nodes.filter { $0.kind == .otherHardLink }.map(\.allocated) == [0])
        #expect(!report.nodes.contains { $0.name == "secret" })
        #expect(throws: (any Error).self) { try DiskMapScanner.scan(f.root.appendingPathComponent("to-outside")) }
    }

    @Test func mapAcceptsInPlaceEditsAndHardLinksButRejectsAReplacedFile() throws {
        let f = try Fixture()
        defer { f.clean() }
        let files = FileManager.default
        let original = try f.file("first", bytes: 13)
        let other = f.root.appendingPathComponent("second")
        try files.linkItem(at: original, to: other)
        let report = try DiskMapScanner.scan(f.root)
        let first = try #require(report.nodes.first { $0.name == "first" })
        let second = try #require(report.nodes.first { $0.name == "second" })
        let writer = try FileHandle(forWritingTo: original)
        try writer.write(contentsOf: Data(repeating: 7, count: 20))
        try writer.close()
        #expect(try report.finderSelectionURL(for: first.id).path == original.path)
        #expect(try report.finderSelectionURL(for: second.id).path == other.path)
        try files.moveItem(at: original, to: f.base.appendingPathComponent("saved"))
        _ = try f.file("first", bytes: 13)
        #expect(throws: CocoaError.self) { try report.finderSelectionURL(for: first.id) }
        #expect(try report.finderSelectionURL(for: second.id).path == other.path)
    }

    @Test func mapRejectsRedirectedParentsAndReplacedPackages() throws {
        let f = try Fixture()
        defer { f.clean() }
        let files = FileManager.default
        let child = try f.file("folder/child", bytes: 7)
        _ = try f.file("Demo.app/Contents/data", bytes: 13)
        let report = try DiskMapScanner.scan(f.root)
        let folder = try #require(report.nodes.first { $0.name == "folder" })
        let file = try #require(report.nodes.first { $0.name == "child" })
        let package = try #require(report.nodes.first { $0.kind == .package })
        let app = f.root.appendingPathComponent("Demo.app")
        #expect(try report.finderSelectionURL(for: package.id).path == app.path)
        #expect(try report.finderSelectionURL(for: folder.id).path == child.deletingLastPathComponent().path)
        let preserved = f.base.appendingPathComponent("preserved")
        try files.moveItem(at: child.deletingLastPathComponent(), to: preserved)
        try files.createSymbolicLink(at: child.deletingLastPathComponent(), withDestinationURL: preserved)
        try files.moveItem(at: app, to: f.base.appendingPathComponent("old-app"))
        _ = try f.file("Demo.app/Contents/data", bytes: 13)
        for node in [folder, file, package] {
            #expect(throws: CocoaError.self) { try report.finderSelectionURL(for: node.id) }
        }
    }

    @Test func packageContentsCountInOneLeafAndAreNotExposedAsChildren() throws {
        let f = try Fixture()
        defer { f.clean() }
        let a = try f.file("Demo.app/Contents/Resources/sub/artwork.dat", bytes: 17_000)
        let b = try f.file("Demo.app/Contents/data", bytes: 2_000)
        _ = try f.file("ordinary.txt", bytes: 3)
        let report = try DiskMapScanner.scan(f.root)
        let package = try #require(report.nodes.first { $0.kind == .package })
        #expect(package.name == "Demo.app" && package.fileCount == 2 && package.children.isEmpty)
        #expect(package.allocated == (try f.blocks(a) + f.blocks(b)))
        #expect(!report.nodes.contains { $0.name == "artwork.dat" })
        #expect(report.nodes[0].logical == 19_003)
    }

    @Test(.enabled(if: geteuid() != 0)) func unreadableDirectoryProducesPartialReportAndKeepsReadableSibling() throws {
        let f = try Fixture()
        defer { f.clean() }
        let inside = try f.file("restricted/hidden", bytes: 100)
        _ = try f.file("visible", bytes: 47)
        let directory = inside.deletingLastPathComponent()
        #expect(chmod(directory.path, 0) == 0)
        defer { _ = chmod(directory.path, 0o700) }
        let report = try DiskMapScanner.scan(f.root)
        #expect(report.progress.unreadable >= 1)
        #expect(report.readErrors.contains { $0.contains("restricted") })
        #expect(report.nodes[0].logical == 47 && report.progress.files == 1)
    }

    @Test func cancelsInFlightTraversalFromAProgressCallback() async throws {
        let f = try Fixture()
        defer { f.clean() }
        _ = try f.file("a.txt", bytes: 1)
        let root = f.root
        let task = Task.detached {
            try DiskMapScanner.scan(root) { progress in
                if progress.entries >= 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func tilesScaleByBytesAndCombineRemainderWithoutOverlap() throws {
        let weights: [Int64] = [400, 200, 100, 50, 50, 0]
        let children = weights.enumerated().map { index, bytes in
            DiskMapNode(id: index, parent: nil, name: "node\(index)", kind: .file,
                        identity: .init(device: 1, inode: ino_t(index)), allocated: bytes)
        }
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let tiles = DiskMapLayout.tiles(children: children, totalBytes: 800, in: bounds, limit: 3)
        #expect(tiles.count == 3 && tiles.last?.node == nil && tiles.last?.bytes == 200)
        for tile in tiles {
            #expect(bounds.contains(tile.frame))
            #expect(abs(tile.frame.width * tile.frame.height / (bounds.width * bounds.height) - Double(tile.bytes) / 800) < 0.00001)
        }
        for (index, tile) in tiles.enumerated() {
            for other in tiles.dropFirst(index + 1) {
                let overlap = tile.frame.intersection(other.frame)
                #expect(overlap.isNull || overlap.width * overlap.height == 0)
            }
        }
        #expect(DiskMapLayout.tiles(children: [], totalBytes: 0, in: bounds).isEmpty)
    }

    @Test func trashThresholdNotifiesOnlyOnAnUpwardCrossing() {
        let rule = TrashReminderRule.mb500
        let lower = TrashReading(bytes: 499_999_999)
        let reached = TrashReading(bytes: 500_000_000)
        let higher = TrashReading(bytes: 9_000_000_000)
        #expect(rule.shouldNotify(from: lower, to: reached))
        #expect(!rule.shouldNotify(from: reached, to: higher))
        #expect(!rule.shouldNotify(from: higher, to: lower))
        #expect(rule.shouldNotify(from: lower, to: higher))
        #expect(!TrashReminderRule.off.shouldNotify(from: lower, to: higher))
        #expect(TrashReminderRule.gb20.threshold == 20_000_000_000)
    }

    @Test func trashReadingsCountVisibleAdditionsAndMeasureAllocatedBlocks() throws {
        let f = try Fixture()
        defer { f.clean() }
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        let item = try f.file("document", bytes: 15423, in: trash)
        let second = try f.file("Folder/inside", bytes: 5603, in: trash)
        let hidden = try f.file(".hidden", bytes: 8132, in: trash)
        try FileManager.default.createSymbolicLink(at: trash.appendingPathComponent("skip"), withDestinationURL: f.root)
        var info = stat()
        try #require(lstat(trash.path, &info) == 0)
        let identity = InventoryItem.Identity(device: info.st_dev, inode: info.st_ino)
        let listing = try TrashReading.measure(home: f.root, rule: .additions, identity: identity)
        #expect(listing.items.count == 2)
        let total = try TrashReading.measure(home: f.root, rule: .gb1, identity: identity)
        let expected = try f.blocks(item) + f.blocks(second) + f.blocks(hidden)
        #expect(total.bytes == expected)
        let backup = f.root.appendingPathComponent("original")
        try FileManager.default.moveItem(at: trash, to: backup)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        #expect(throws: DiskMapScope.TrashError.changed) {
            try TrashReading.measure(home: f.root, rule: .additions, identity: identity)
        }
    }

    @MainActor @Test func localTrashMonitorIsOptInSilentAtStartupAndKeepsNamesPrivate() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        var requests: [UNNotificationRequest] = []
        var checks = 0
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { checks += 1; return true },
                                    deliver: { requests.append($0) })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.start()
        #expect(alerts.state == .off && checks == 0)
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        _ = try f.file("Existing", bytes: 26, in: trash)
        alerts.update(.additions)
        for _ in 0..<100 where alerts.state == .checking { try await Task.sleep(for: .milliseconds(30)) }
        try #require(alerts.state == .monitoring && requests.isEmpty)
        let item = try f.file("PrivateFixture", bytes: 1236, in: trash)
        _ = try f.file("SecondFixture", bytes: 583, in: trash)
        for _ in 0..<150 where requests.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(NavewayNotificationRoute(identifier: request.identifier) == .trash)
        #expect(NavewayNotificationRoute(identifier: request.identifier + ".old") == nil)
        #expect(!request.content.title.contains("Fixture") && !request.content.body.contains("Fixture"))
        #expect(request.content.userInfo.isEmpty && request.content.attachments.isEmpty)
        try FileManager.default.moveItem(at: item, to: f.root.appendingPathComponent("Back"))
        try await Task.sleep(for: .milliseconds(750))
        #expect(requests.count == 1)
        alerts.update(.off)
        _ = try f.file("Disabled", bytes: 583, in: trash)
        try await Task.sleep(for: .milliseconds(620))
        #expect(requests.count == 1 && alerts.state == .off)
    }

    @MainActor @Test func missingNotificationsAndRedirectedTrashNeverCauseAnAutomaticPromptOrPost() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        try FileManager.default.createSymbolicLink(at: trash, withDestinationURL: f.root)
        var allowed = false
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { allowed },
                                    deliver: { _ in Issue.record("Posted without an eligible folder") })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.gb1)
        for _ in 0..<80 where alerts.state == .checking { try await Task.sleep(for: .milliseconds(15)) }
        #expect(alerts.state == .notifications)
        allowed = true
        let reopened = TrashReminders(home: f.root, defaults: defaults, allowed: { true }, deliver: { _ in })
        #expect(reopened.rule == .gb1)
        alerts.start()
        for _ in 0..<80 where alerts.state == .checking { try await Task.sleep(for: .milliseconds(15)) }
        #expect(alerts.state == .unavailable)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: trash.path) == f.root.path)
    }

    @MainActor private func waitUntil(_ ready: () -> Bool) async throws {
        for _ in 0..<160 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(ready())
    }

    @MainActor @Test func trashWatchFollowsAccessChangesWhileTheReviewIsClosed() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        _ = try f.file("Existing", bytes: 3, in: trash)
        var allowed = false
        var delivered = 0
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { allowed }, deliver: { _ in delivered += 1 })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.additions)
        try await waitUntil { alerts.state == .notifications }
        allowed = true
        alerts.recheckPermission()
        try await waitUntil { alerts.state == .monitoring }
        allowed = false
        alerts.recheckPermission()
        try await waitUntil { alerts.state == .notifications }
        _ = try f.file("WhileDisabled", bytes: 3, in: trash)
        allowed = true
        alerts.recheckPermission()
        try await waitUntil { alerts.state == .monitoring }
        #expect(delivered == 0 && alerts.rule == .additions)
        _ = try f.file("AfterRecovery", bytes: 3, in: trash)
        try await waitUntil { delivered == 1 }
        #expect(alerts.state == .monitoring && defaults.integer(forKey: TrashReminders.key) == -1)
    }

    @MainActor @Test func permissionRecheckKeepsThePendingTrashChangeAndItsBaseline() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        _ = try f.file("Before", bytes: 3, in: trash)
        var delivered = 0, checks = 0
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { checks += 1; return true },
                                    deliver: { _ in delivered += 1 })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.additions)
        try await waitUntil { alerts.state == .monitoring }
        _ = try f.file("Pending", bytes: 3, in: trash)
        alerts.recheckPermission()
        try await waitUntil { checks >= 2 }
        #expect(alerts.state == .monitoring)
        try await waitUntil { delivered == 1 }
        #expect(alerts.state == .monitoring && checks >= 3)
    }

    @MainActor @Test func lateTrashNotificationIsWithdrawnOnRevocationOrExplicitStop() async throws {
        for revoke in [true, false] {
            let f = try Fixture()
            let suite = "naveway.trash." + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
            _ = try f.file("Before", bytes: 3, in: trash)
            var allowed = true
            var pending: CheckedContinuation<Void, Never>?
            var withdrawn: [String] = []
            let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { allowed },
                                        withdraw: { withdrawn.append($0) }, deliver: { _ in
                await withCheckedContinuation { pending = $0 }
            })
            defer {
                alerts.update(.off)
                pending?.resume()
                defaults.removePersistentDomain(forName: suite)
                f.clean()
            }
            alerts.update(.additions)
            try await waitUntil { alerts.state == .monitoring }
            _ = try f.file("After", bytes: 3, in: trash)
            try await waitUntil { pending != nil }
            if revoke {
                allowed = false
                alerts.recheckPermission()
                try await waitUntil { alerts.state == .notifications }
            } else {
                alerts.update(.off)
            }
            #expect(withdrawn.isEmpty)
            pending?.resume()
            pending = nil
            try await waitUntil { !withdrawn.isEmpty }
            #expect(withdrawn == [TrashReminders.identifier])
            #expect(alerts.state == (revoke ? .notifications : .off))
        }
    }

    @MainActor @Test func repeatedTrashPreferenceKeepsThePendingAddition() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        _ = try f.file("Before", bytes: 3, in: trash)
        var delivered = 0
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { true }, deliver: { _ in delivered += 1 })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.additions)
        try await waitUntil { alerts.state == .monitoring }
        _ = try f.file("After", bytes: 3, in: trash)
        alerts.update(.additions)
        #expect(alerts.state == .monitoring)
        try await waitUntil { delivered == 1 }
    }

    @MainActor @Test func delayedPermissionChecksCannotPauseANewerTrashWatch() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let trash = try #require(DiskMapScope.homeTrash(home: f.root).trashFolder)
        _ = try f.file("Initial", bytes: 3, in: trash)
        var delayed = false
        var checks = 0
        var reply: CheckedContinuation<Bool, Never>?
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: {
            checks += 1
            if delayed { return await withCheckedContinuation { reply = $0 } }
            return true
        }, deliver: { _ in Issue.record("No folder additions") })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.additions)
        try await waitUntil { alerts.state == .monitoring }
        delayed = true
        alerts.recheckPermission()
        try await waitUntil { reply != nil }
        delayed = false
        alerts.recheckPermission()
        try await waitUntil { checks == 3 }
        reply?.resume(returning: false)
        reply = nil
        try await Task.sleep(for: .milliseconds(50))
        #expect(alerts.state == .monitoring)
        delayed = true
        alerts.recheckPermission()
        try await waitUntil { reply != nil }
        alerts.update(.off)
        delayed = false
        reply?.resume(returning: true)
        alerts.recheckPermission()
        try await Task.sleep(for: .milliseconds(50))
        #expect(alerts.state == .off && alerts.rule == .off && checks == 4)
    }

    @MainActor @Test func foregroundPermissionChecksNeverRetryAnUnavailableTrashFolder() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        var checks = 0
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: { checks += 1; return true },
                                    deliver: { _ in Issue.record("No Trash folder") })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.additions)
        try await waitUntil { alerts.state == .unavailable }
        alerts.recheckPermission()
        try await Task.sleep(for: .milliseconds(50))
        #expect(alerts.state == .unavailable && checks == 1)
    }

    @MainActor @Test func aLateGrantCannotReviveTrashRemindersAfterTheyAreTurnedOff() async throws {
        let f = try Fixture()
        let suite = "naveway.trash." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        var pending: CheckedContinuation<Bool, Never>?
        var checks = 0
        let alerts = TrashReminders(home: f.root, defaults: defaults, allowed: {
            checks += 1
            if checks != 2 { return false }
            return await withCheckedContinuation { pending = $0 }
        }, deliver: { _ in Issue.record("Disabled reminders") })
        defer { alerts.update(.off); defaults.removePersistentDomain(forName: suite); f.clean() }
        alerts.update(.additions)
        try await waitUntil { alerts.state == .notifications }
        alerts.recheckPermission()
        try await waitUntil { pending != nil }
        alerts.update(.off)
        pending?.resume(returning: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(checks == 2 && alerts.state == .off && alerts.rule == .off)
    }
}
