import Foundation
import SQLite3
import Testing
@testable import Naveway

struct PersonalStorageTests {
    private let files = FileManager.default
    private let currentID = "00008103-001A2B3C4D5E6F78"
    private let legacyID = "0123456789abcdef0123456789abcdef01234567"
    private let backupDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test @MainActor func finderOpensOnlyScannedDownloadAndBackupFoldersIncludingEmptyDirectories() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        for scope in [PersonalStorage.downloads, .deviceBackups] {
            let root = scope.folder(in: home)
            var scanned: FinderNavigation.Folder?
            _ = try scope.scan(home: home) { scanned = $0 }
            #expect(scanned == nil)
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            let empty = try scope.scan(home: home) { scanned = $0 }
            #expect(empty.groups.isEmpty)
            let folder = try #require(scanned)
            let added = root.appendingPathComponent("after-scan")
            try Data("new child".utf8).write(to: added)
            var requests: [URL] = []
            func open(_ url: URL, _ bundle: String) async throws {
                #expect(bundle == "com.apple.finder")
                requests.append(url)
            }
            try await folder.openInFinder(using: open)
            let moved = home.appendingPathComponent("old-" + root.lastPathComponent)
            try files.moveItem(at: root, to: moved)
            await #expect(throws: FinderNavigation.FinderFailure.folderChanged) { try await folder.openInFinder(using: open) }
            try files.createDirectory(at: root, withIntermediateDirectories: false)
            await #expect(throws: FinderNavigation.FinderFailure.folderChanged) { try await folder.openInFinder(using: open) }
            #expect(requests == [root])
            _ = try scope.scan(home: home) { scanned = $0 }
            let replacement = try #require(scanned)
            #expect(folder.identity != replacement.identity)
            try await replacement.openInFinder(using: open)
            #expect(requests == [root, root])
            #expect(try Data(contentsOf: moved.appendingPathComponent("after-scan")) == Data("new child".utf8))
        }
    }

    @Test @MainActor func backupFolderRedirectedThroughAParentNeverGoesToFinder() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let scope = PersonalStorage.deviceBackups
        let root = scope.folder(in: home)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var scanned: FinderNavigation.Folder?
        _ = try scope.scan(home: home) { scanned = $0 }
        let folder = try #require(scanned)
        let parent = root.deletingLastPathComponent()
        let moved = home.appendingPathComponent("moved")
        try files.moveItem(at: parent, to: moved)
        try files.createSymbolicLink(at: parent, withDestinationURL: moved)
        #expect(InventoryItem(url: root, directory: true)?.identity == folder.identity)
        await #expect(throws: FinderNavigation.FinderFailure.folderChanged) {
            try await folder.openInFinder { _, _ in Issue.record("Unexpected Finder request") }
        }
        #expect(throws: FinderNavigation.FinderFailure.folderChanged) { try scope.scan(home: home) }
    }

    @Test func replacedDownloadFolderDoesNotYieldReviewableResultsFromAnotherDirectory() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let original = try make("Downloads/original", in: home)
        let replacement = try make("Replacement/other", in: home)
        #expect(throws: FinderNavigation.FinderFailure.folderChanged) {
            try PersonalStorage.downloads.scan(home: home) { folder in
                do {
                    try files.moveItem(at: folder.url, to: home.appendingPathComponent("old"))
                    try files.moveItem(at: replacement.deletingLastPathComponent(), to: folder.url)
                } catch { Issue.record(error) }
            }
        }
        #expect(files.fileExists(atPath: home.appendingPathComponent("old/" + original.lastPathComponent).path))
    }

    @MainActor @Test func replacingTheReviewedParentBlocksDownloadsAndBackupsEvenWhenChildrenReturn() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let pdf = try make("Downloads/A.pdf", in: home)
        let backup = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        for (scope, item) in [(PersonalStorage.downloads, pdf), (.deviceBackups, backup)] {
            let root = scope.folder(in: home)
            let old = home.appendingPathComponent(UUID().uuidString)
            let report = try scope.scan(home: home)
            let entries = try #require(report.groups[scope.group])
            try #require(entries.map(\.id) == [item])
            try files.moveItem(at: root, to: old)
            try files.createDirectory(at: root, withIntermediateDirectories: false)
            try files.moveItem(at: old.appendingPathComponent(item.lastPathComponent), to: item)
            let result = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in
                Issue.record("A different parent requires a fresh review.")
            })
            #expect(result.moved == 0 && result.failures.map(\.id) == [item])
            let fresh = try #require(scope.scan(home: home).groups[scope.group])
            let retry = await UnifiedCleanup.move(fresh, running: { [] }, trash: { _ in })
            #expect(retry.moved == 1 && retry.failures.isEmpty)
        }
    }

    @Test func downloadReviewMeasuresBothFilesAndFoldersWithoutFollowingLinksOrPartialDownloads() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let file = try make("Downloads/report.pdf", in: home, data: Data(repeating: 5, count: 10))
        let folderFile = try make("Downloads/finished/resource.bin", in: home, data: Data(repeating: 2, count: 12))
        try files.linkItem(at: file, to: folderFile.deletingLastPathComponent().appendingPathComponent("report copy.pdf"))
        _ = try make("Downloads/active.zip.crdownload", in: home)
        _ = try make("Downloads/another/item.part", in: home)
        _ = try make("Downloads/.spotlight", in: home)
        let privateFile = try make("Documents/private.pdf", in: home)
        try files.createSymbolicLink(at: file.deletingLastPathComponent().appendingPathComponent("link.pdf"),
                                     withDestinationURL: privateFile)
        try files.createSymbolicLink(at: folderFile.deletingLastPathComponent().appendingPathComponent("linked.pdf"),
                                     withDestinationURL: privateFile)

        let report = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(report.groups[.downloads])
        #expect(Set(entries.map(\.id.path)) == [file.path, folderFile.deletingLastPathComponent().path])
        #expect(Set(report.finderItems.map(\.id.lastPathComponent)) == ["active.zip.crdownload", "another"])
        let measurement = report.overview(selecting: Set(entries.map(\.id))).overall.selected
        #expect(measurement.count == 2 && measurement.unmeasuredDirectories == 0 && measurement.logicalFileBytes == 22)
        #expect(try UnifiedCleanup.scan(home: home).groups[.downloads] == nil)
    }

    @Test func unfinishedDownloadsKeepTheirDestinationFilesAndFoldersInFinderReview() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let suffixes = ["aria2", "part", "crdownload", "download", "partial", "filepart", "opdownload"]
        var expected = Set<String>()
        for suffix in suffixes {
            let name = "archive-\(suffix).zip"
            _ = try make("Downloads/\(name)", in: home)
            _ = try make("Downloads/\(name).\(suffix)", in: home)
            expected.formUnion([name, "\(name).\(suffix)"])
        }
        _ = try make("Downloads/samples/one.bin", in: home)
        let marker = try make("Downloads/samples.aria2", in: home)
        expected.formUnion(["samples", "samples.aria2"])
        _ = try make("Downloads/samples.txt", in: home)
        _ = try make("Downloads/finished.aria2.txt", in: home)

        let review = try PersonalStorage.downloads.scan(home: home)
        let selectable = try #require(review.groups[.downloads])
        #expect(Set(selectable.map(\.id.lastPathComponent)) == ["samples.txt", "finished.aria2.txt"])
        #expect(Set(review.finderItems.map(\.id.lastPathComponent)) == expected)
        #expect(review.finderItems.allSatisfy { $0.reason.contains("unfinished download") })

        try files.removeItem(at: marker)
        let refreshed = try PersonalStorage.downloads.scan(home: home)
        let folder = try #require(refreshed.groups[.downloads]?.first { $0.id.lastPathComponent == "samples" })
        #expect(folder.measuredDirectory?.logicalBytes == 7)
    }

    @Test func mixedCaseProgressExtensionsProtectTheirExactDestinations() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let extensions = ["aRia2", "Part", "CrDownLoad", "DownLoad", "PARTIAL", "FilePart", "opDownload"]
        let destinations = extensions.indices.map { "Archive-\($0).zip" }
        let markers = zip(destinations, extensions).map { "\($0).\($1)" }
        let names = markers + ["Extra.PART.txt", "Complete", "Folder.ArIa2"]
        #expect(DownloadedItem.ProgressFiles.targets(in: names) == Set(destinations + ["Folder"]))
        for name in names + destinations {
            _ = try make("Downloads/\(name)", in: home)
        }
        _ = try make("Downloads/Folder/inside.png", in: home)
        let report = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(report.groups[.downloads])
        #expect(Set(entries.map(\.id.lastPathComponent)) == ["Extra.PART.txt", "Complete"])
        #expect(Set(report.finderItems.map(\.id.lastPathComponent)) == Set(markers + destinations + ["Folder", "Folder.ArIa2"]))
    }

    @Test func progressChecksRefreshWhenMixedCaseMarkersChangeDuringOnePass() throws {
        // Allow this test to exercise a case-sensitive volume even if the user's default temp folder isn't on one.
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let home = (temp ?? files.temporaryDirectory).resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: home) }
        let first = try make("Downloads/one.zip", in: home)
        let second = try make("Downloads/two.zip", in: home)
        let progress = DownloadedItem.ProgressFiles()
        for (scope, suffix) in [(DownloadedItem.ProgressFiles.Scope.downloads, "CrDownload"), (.homebrew, "LoCk")] {
            try progress.check(first, scope: scope)
            let marker = try make("Downloads/two.zip." + suffix, in: home)
            #expect(throws: CocoaError.self) { try progress.check(second, scope: scope) }
            let fresh = DownloadedItem.ProgressFiles()
            #expect(throws: CocoaError.self) { try fresh.check(second, scope: scope) }
            try files.removeItem(at: marker)
            try fresh.check(second, scope: scope)
            try progress.check(second, scope: scope)
        }
    }

    @MainActor
    @Test func mixedCaseProgressAppearingAtPreflightOrMidBatchProtectsTheFile() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let first = try make("Downloads/first.txt", in: home)
        let target = try make("Downloads/later.zip", in: home)
        let report = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(report.groups[.downloads])
        let marker = try make("Downloads/later.zip.CrDownLoad", in: home)
        let blocked = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in
            Issue.record("The marker was present before confirmation")
        })
        #expect(blocked.moved == 0 && blocked.failures.map(\.id) == [target])
        try files.removeItem(at: marker)
        let staged = home.appendingPathComponent("moved.txt")
        let result = await UnifiedCleanup.move(entries, running: { [] }, trash: { path in
            guard path == first else { Issue.record("New marker ignored"); return }
            try FileManager.default.moveItem(at: first, to: staged)
            try Data("progress".utf8).write(to: marker)
        })
        #expect(result.moved == 1 && result.failures.map(\.id) == [target])
        #expect(try Data(contentsOf: target) == Data("fixture".utf8))
        #expect(try Data(contentsOf: marker) == Data("progress".utf8))
    }

    @MainActor @Test(arguments: [false, true])
    func rewrittenDownloadWithPreservedSizeAndTimeBlocksCleanup(duringMove: Bool) async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let first = try make("Downloads/A.pdf", in: home)
        let second = try make("Downloads/B.txt", in: home)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try files.setAttributes([.modificationDate: stamp], ofItemAtPath: second.path)
        let report = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(report.groups[.downloads])
        try #require(entries.map(\.id) == [first, second])
        let rewrite: @Sendable () throws -> Void = {
            let handle = try FileHandle(forWritingTo: second)
            try handle.write(contentsOf: Data("changed".utf8))
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: second.path)
        }
        if !duringMove { try rewrite() }
        let result = await UnifiedCleanup.move(entries, running: { [] }, trash: { url in
            if duringMove && url == first { try rewrite() }
        })
        #expect(result.moved == (duringMove ? 1 : 0))
        #expect(result.skipped == (duringMove ? 0 : 1))
        #expect(result.failures.map(\.id) == [second])
        #expect(try Data(contentsOf: second) == Data("changed".utf8))
        let refreshed = try PersonalStorage.downloads.scan(home: home)
        let reviewed = try #require(refreshed.groups[.downloads])
        let retry = await UnifiedCleanup.move(reviewed, running: { [] }, trash: { _ in })
        #expect(retry.moved == 2 && retry.failures.isEmpty)
    }

    @Test func deniedDownloadsShowAnAccessErrorAndRecoverOnRescan() throws {
        let home = fixtureHome()
        let folder = PersonalStorage.downloads.folder(in: home)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? files.removeItem(at: home)
        }
        let original = try make("Downloads/check.txt", in: home)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        if !files.isReadableFile(atPath: folder.path) {
            do {
                _ = try PersonalStorage.downloads.scan(home: home)
                Issue.record("An inaccessible Downloads folder must not appear empty")
            } catch let error as CocoaError {
                #expect(error.code == .fileReadNoPermission)
                #expect(error.localizedDescription.contains("Downloads Folder access"))
            }
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let visible = try PersonalStorage.downloads.scan(home: home)
        #expect(visible.groups[.downloads]?.map(\.id) == [original])
    }

    @Test func deniedBackupRootGivesAccessGuidanceAndRecoversWithoutAnAutomaticMove() throws {
        let home = fixtureHome()
        let root = PersonalStorage.deviceBackups.folder(in: home)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? files.removeItem(at: home)
        }
        let missing = try PersonalStorage.deviceBackups.scan(home: home)
        #expect(missing.groups.isEmpty && missing.unreadable == 0)
        let backup = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        if !files.isReadableFile(atPath: root.path) {
            do {
                _ = try PersonalStorage.deviceBackups.scan(home: home)
                Issue.record("A denied backup root appeared empty")
            } catch let error as CocoaError {
                #expect(error.code == .fileReadNoPermission && error.localizedDescription.contains("local backups"))
            }
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let restored = try PersonalStorage.deviceBackups.scan(home: home)
        #expect(restored.groups[.deviceBackups]?.map(\.id.path) == [backup.path])
    }

    @Test func deniedBackupMetadataDiffersFromAnIncompleteBackupAndKeepsOtherResults() throws {
        let home = fixtureHome()
        let backup = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let info = backup.appendingPathComponent("Info.plist")
        defer {
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: info.path)
            try? files.removeItem(at: home)
        }
        let other = try makeBackup(in: home, name: legacyID, target: legacyID, encrypted: false, legacy: true)
        let activeID = "00008103-1122334455667788"
        let active = try makeBackup(in: home, name: activeID, target: activeID, encrypted: false, status: "running")
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: info.path)
        if !files.isReadableFile(atPath: info.path) {
            let report = try PersonalStorage.deviceBackups.scan(home: home)
            #expect(report.unreadable == 1)
            #expect(report.groups[.deviceBackups]?.map(\.id.path) == [other.path])
            #expect(report.finderItems.first { $0.id.path == backup.path }?.reason == "Naveway could not read all files in this item. Check access before rescanning.")
            #expect(report.finderItems.first { $0.id.path == active.path }?.reason == "The backup is in use or incomplete. Wait for the backup to finish, then rescan.")
            #expect(report.overview(selecting: Set(report.finderItems.map(\.id))).selection.isEmpty)
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: info.path)
        let restored = try PersonalStorage.deviceBackups.scan(home: home)
        #expect(restored.unreadable == 0 && restored.groups[.deviceBackups]?.count == 2 && restored.finderItems.count == 1)
    }

    @Test func unreadableDownloadsRemainOutsideTheReclaimableTotal() throws {
        let home = fixtureHome()
        let publicFile = try make("Downloads/visible.txt", in: home)
        let nested = try make("Downloads/Package/Blocked/readme.txt", in: home)
        let folder = nested.deletingLastPathComponent()
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? files.removeItem(at: home)
        }
        _ = try make("Downloads/partial.crdownload", in: home)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        if !files.isReadableFile(atPath: folder.path) {
            let result = try PersonalStorage.downloads.scan(home: home)
            #expect(result.unreadable == 1 && result.finderItems.count == 2)
            #expect(result.groups[.downloads]?.map(\.id) == [publicFile])
            #expect(result.finderItems.first { $0.id.lastPathComponent == "Package" }?.reason == "Naveway could not read all files in this item. Check access before rescanning.")
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let restored = try PersonalStorage.downloads.scan(home: home)
        #expect(restored.unreadable == 0 && restored.groups[.downloads]?.count == 2 && restored.finderItems.count == 1)
        #expect(try Data(contentsOf: nested) == Data("fixture".utf8))
    }

    @Test func deniedPathLookupDoesNotAppearAsAnEmptyDownloadsFolder() throws {
        let home = fixtureHome()
        let root = PersonalStorage.downloads.folder(in: home)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? files.removeItem(at: home)
        }
        _ = try make("Downloads/a.txt", in: home)
        _ = try make("Downloads/b.txt", in: home)
        try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: root.path)
        if !files.isExecutableFile(atPath: root.path) {
            do {
                let report = try PersonalStorage.downloads.scan(home: home)
                #expect(report.unreadable == 2 && report.groups.isEmpty)
            } catch let error as CocoaError {
                #expect(error.code == .fileReadNoPermission)
            }
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        #expect(try PersonalStorage.downloads.scan(home: home).groups[.downloads]?.count == 2)
    }

    @MainActor
    @Test func newProgressFilesAfterDownloadReviewBlockTheWholeSelection() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        _ = try make("Downloads/finished.pdf", in: home)
        _ = try make("Downloads/video.mp4", in: home)
        _ = try make("Downloads/photos/a.jpg", in: home)
        let review = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(review.groups[.downloads])
        #expect(entries.count == 3)
        _ = try make("Downloads/video.mp4.part", in: home)
        _ = try make("Downloads/photos.aria2", in: home)
        let blocked = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in
            Issue.record("An unfinished transfer passed preflight")
        })
        #expect(blocked.requested == 3 && blocked.moved == 0)
        #expect(Set(blocked.failures.map(\.id.lastPathComponent)) == ["video.mp4", "photos"])
    }

    @MainActor
    @Test func downloadProgressStartingDuringCleanupBlocksThatMoveWithoutFollowingLinks() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let other = try make("Downloads/a.txt", in: home)
        let destination = try make("Downloads/b.zip", in: home)
        let review = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(review.groups[.downloads])
        #expect(entries.map(\.id) == [other, destination])
        let simulatedTrash = home.appendingPathComponent("staged.txt")
        let marker = home.appendingPathComponent("Downloads/b.zip.aria2")
        let absent = home.appendingPathComponent("absent")
        let result = await UnifiedCleanup.move(entries, running: { [] }, trash: { url in
            guard url == other else { Issue.record("Destination was still in use"); return }
            try FileManager.default.moveItem(at: url, to: simulatedTrash)
            try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: absent)
        })
        #expect(result.moved == 1 && result.failures.map(\.id) == [destination])
        #expect(try Data(contentsOf: destination) == Data("fixture".utf8))
        #expect(!files.fileExists(atPath: absent.path))
    }

    @Test func recognizesCompletedCurrentAndArchivedBackupsAndKeepsIncompleteOnesInFinderReview() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let current = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let archiveName = currentID + "-20261210-020304"
        let archive = try makeBackup(in: home, name: archiveName, target: currentID, encrypted: true)
        let legacy = try makeBackup(in: home, name: legacyID, target: legacyID, encrypted: false, legacy: true)
        let activeID = "00008103-1122334455667788"
        let active = try makeBackup(in: home, name: activeID, target: activeID, encrypted: false, status: "running")
        let unrecognized = try makeBackup(in: home, name: "unrecognized", target: currentID, encrypted: false)
        let journalID = "00008103-0000000000000000"
        let journal = try makeBackup(in: home, name: journalID, target: journalID, encrypted: false)
        try Data("pending write".utf8).write(to: journal.appendingPathComponent("Manifest.db-wal"))
        let linkedBackup = current.deletingLastPathComponent().appendingPathComponent("00008103-1010101010101010")
        try files.createSymbolicLink(at: linkedBackup, withDestinationURL: current)

        let report = try PersonalStorage.deviceBackups.scan(home: home)
        let entries = try #require(report.groups[.deviceBackups])
        #expect(Set(entries.map(\.id.path)) == Set([current, archive, legacy].map(\.path)))
        #expect(Set(report.finderItems.map(\.id.path)) == Set([active, unrecognized, journal].map(\.path)))

        let archived = try #require(entries.first { $0.id.path == archive.path })
        guard case let .deviceBackup(metadata) = archived.source else { Issue.record("Expected a device backup"); return }
        #expect(metadata.archived && metadata.encrypted && metadata.date == backupDate)
        #expect(metadata.deviceName == "Fixture iPhone" && metadata.version == "18.5")
        #expect(archived.measuredDirectory?.logicalBytes ?? 0 > 16)
        #expect(try UnifiedCleanup.scan(home: home).groups[.deviceBackups] == nil)
    }

    @Test(arguments: ["Info.plist", "Status.plist", "Manifest.plist", "Manifest.db"])
    func backupReviewRejectsMetadataRewrittenBeforeTheDirectorySnapshot(_ name: String) throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let backup = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let root = backup.deletingLastPathComponent()
        let file = backup.appendingPathComponent(name)
        try files.setAttributes([.modificationDate: backupDate], ofItemAtPath: file.path)
        let original = try #require(InventoryItem(url: file))
        var changed = false
        #expect(throws: CocoaError.self) {
            try LocalDeviceBackup.scan(backup, in: root) { folder, parent in
                if name == "Manifest.db" {
                    var db: OpaquePointer?
                    try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
                    defer { sqlite3_close(db) }
                    try #require(sqlite3_exec(db, "PRAGMA user_version=42", nil, nil, nil) == SQLITE_OK)
                } else {
                    let input = try Data(contentsOf: file)
                    let plist = try PropertyListSerialization.propertyList(from: input, format: nil)
                    var fields = try #require(plist as? [String: Any])
                    switch name {
                    case "Info.plist": fields["Device Name"] = "Updated iPhone"
                    case "Status.plist": fields["Date"] = backupDate.addingTimeInterval(3600)
                    default: fields["IsEncrypted"] = true
                    }
                    let bytes = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
                    try #require(input.count == bytes.count && input != bytes)
                    let handle = try FileHandle(forWritingTo: file)
                    try handle.write(contentsOf: bytes)
                    try handle.close()
                }
                try files.setAttributes([.modificationDate: backupDate], ofItemAtPath: file.path)
                let current = try #require(InventoryItem(url: file))
                try #require(original.matchesVersion(of: current) && current.writeVersion != original.writeVersion)
                changed = true
                return try ReviewedDirectory.scan(folder, in: parent, allowsLinks: false)
            }
        }
        #expect(changed)
        let fresh = try #require(try LocalDeviceBackup.scan(backup, in: root))
        if name == "Info.plist" { #expect(fresh.deviceName == "Updated iPhone") }
        if name == "Status.plist" { #expect(fresh.date == backupDate.addingTimeInterval(3600)) }
        if name == "Manifest.plist" { #expect(fresh.encrypted) }
        try fresh.verifyReady(running: [])
    }

    @Test func unsupportedBackupDatabaseVersionsStayOutOfTheCleanupBatch() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let backup = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let index = backup.appendingPathComponent("Manifest.db")
        var data = try Data(contentsOf: index)
        data[19] = 3
        try data.write(to: index)
        let result = try PersonalStorage.deviceBackups.scan(home: home)
        #expect(result.groups[.deviceBackups] == nil)
        #expect(result.finderItems.map(\.item.url) == [backup])
        #expect(try Data(contentsOf: index) == data)
    }

    @Test func onlyRealArchiveDatesAndFiniteBackupTimestampsAreEligibleForCleanup() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let valid = try makeBackup(in: home, name: currentID + "-20240229-235959", target: currentID, encrypted: false)
        for suffix in ["20260229-180000", "20261131-120000", "20261201-246100", "20261201-000060"] {
            _ = try makeBackup(in: home, name: currentID + "-" + suffix, target: currentID, encrypted: false)
        }
        let invalid = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let status: [String: Any] = ["SnapshotState": "finished", "Date": Date(timeIntervalSinceReferenceDate: .infinity)]
        try PropertyListSerialization.data(fromPropertyList: status, format: .binary, options: 0)
            .write(to: invalid.appendingPathComponent("Status.plist"))
        let report = try PersonalStorage.deviceBackups.scan(home: home)
        #expect(report.groups[.deviceBackups]?.map(\.id) == [valid])
        #expect(report.finderItems.count == 5)
    }

    @Test func ambiguousBackupIndexesAndMalformedMetadataAreFinderOnly() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let modern = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let legacy = try makeBackup(in: home, name: legacyID, target: legacyID, encrypted: false, legacy: true)
        let extraIndex = modern.appendingPathComponent("Manifest.mbdb")
        try files.copyItem(at: legacy.appendingPathComponent("Manifest.mbdb"), to: extraIndex)
        let held = try FileHandle(forReadingFrom: extraIndex)
        defer { try? held.close() }
        try Data([1]).write(to: legacy.appendingPathComponent("Manifest.db-wal"))
        let damaged = try makeBackup(in: home, name: legacyID + "-20261001-000000", target: legacyID,
                                     encrypted: false, legacy: true)
        try Data("mbdb\0\0".utf8).write(to: damaged.appendingPathComponent("Manifest.mbdb"))
        let wrongType = try makeBackup(in: home, name: currentID + "-20261001-000000", target: currentID, encrypted: true)
        try PropertyListSerialization.data(fromPropertyList: ["IsEncrypted": 1], format: .binary, options: 0)
            .write(to: wrongType.appendingPathComponent("Manifest.plist"))
        let report = try PersonalStorage.deviceBackups.scan(home: home)
        #expect(report.groups.isEmpty)
        #expect(Set(report.finderItems.map(\.id)) == [modern, legacy, damaged, wrongType])
    }

    @Test(arguments: [512, 4096, 65_536])
    func incompleteSQLiteBackupIndexesStayOutOfCleanup(pageSize: Int) throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let folder = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false, pageSize: pageSize)
        let index = folder.appendingPathComponent("Manifest.db")
        let contents = try Data(contentsOf: index)
        try #require(contents.count >= 2 * pageSize)
        #expect(try PersonalStorage.deviceBackups.scan(home: home).groups[.deviceBackups]?.count == 1)

        // A recognizable prefix can survive a cancelled copy, even after losing whole pages.
        for length in [16, 100, pageSize - 1, pageSize, contents.count - 1] {
            try contents.prefix(length).write(to: index)
            let report = try PersonalStorage.deviceBackups.scan(home: home)
            #expect(report.groups.isEmpty && report.finderItems.map(\.id) == [folder], "remaining bytes \(length)")
        }
        try contents.write(to: index)
        #expect(try PersonalStorage.deviceBackups.scan(home: home).groups[.deviceBackups]?.count == 1)
        #expect(try Data(contentsOf: index) == contents)
    }

    @MainActor
    @Test func finderReviewUsesTheScannedItemsAndRejectsReplacements() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let download = try make("Downloads/finished.pdf", in: home)
        let partial = try make("Downloads/unfinished.crdownload", in: home)
        let complete = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let unfinishedID = "00008103-1122334455667788"
        let unfinished = try makeBackup(in: home, name: unfinishedID, target: unfinishedID,
                                        encrypted: false, status: "running")
        let downloads = try PersonalStorage.downloads.scan(home: home)
        let backups = try PersonalStorage.deviceBackups.scan(home: home)
        let downloadRow = try #require(downloads.groups[.downloads]?.first)
        let partialRow = try #require(downloads.finderItems.first)
        let backupRow = try #require(backups.groups[.deviceBackups]?.first)
        let unfinishedRow = try #require(backups.finderItems.first)

        var revealed: [String] = []
        let select: ([URL]) -> Void = { revealed += $0.map(\.path) }
        let handle = try FileHandle(forWritingTo: download)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("new content at the same location".utf8))
        try handle.close()
        try FinderNavigation.reveal(downloadRow.item, using: select)
        try FinderNavigation.reveal(partialRow.item, using: select)
        try FinderNavigation.reveal(backupRow.item, using: select)
        try FinderNavigation.reveal(unfinishedRow.item, using: select)
        #expect(revealed == [download, partial, complete, unfinished].map(\.path))

        try files.moveItem(at: partial, to: home.appendingPathComponent("original-download"))
        try Data("replacement".utf8).write(to: partial)
        let movedBackup = home.appendingPathComponent("original-backup", isDirectory: true)
        try files.moveItem(at: complete, to: movedBackup)
        try files.createSymbolicLink(at: complete, withDestinationURL: movedBackup)
        #expect(throws: CocoaError.self) { try FinderNavigation.reveal(partialRow.item, using: select) }
        #expect(throws: CocoaError.self) { try FinderNavigation.reveal(backupRow.item, using: select) }
        #expect(revealed == [download, partial, complete, unfinished].map(\.path))
    }

    @MainActor
    @Test func rechecksTheBackupIndexAndMovesOnlyAConfirmedDeviceBackup() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let first = try makeBackup(in: home, name: currentID, target: currentID, encrypted: false)
        let archiveName = currentID + "-20251210-010203"
        let other = try makeBackup(in: home, name: archiveName, target: currentID, encrypted: true)
        let report = try PersonalStorage.deviceBackups.scan(home: home)
        let selected = try #require(report.groups[.deviceBackups]?.first { $0.id.path == first.path })
        let index = first.appendingPathComponent("Manifest.db")
        let original = try Data(contentsOf: index)
        let staged = home.appendingPathComponent("fixture-trash", isDirectory: true)

        let handle = try FileHandle(forReadingFrom: index)
        defer { try? handle.close() }
        let opened = await UnifiedCleanup.move([selected], running: { [] }, trash: { path in
            try FileManager.default.moveItem(at: path, to: staged)
        })
        #expect(opened.moved == 0 && opened.failures.first?.message.contains("in use") == true)
        try handle.close()

        let moving = await UnifiedCleanup.move([selected], running: { [] }, trash: { path in
            try FileManager.default.moveItem(at: path, to: staged)
        })
        #expect(moving.moved == 1 && moving.failures.isEmpty)
        #expect(!files.fileExists(atPath: first.path) && files.fileExists(atPath: other.path))
        try files.moveItem(at: staged, to: first)
        #expect(try Data(contentsOf: index) == original)
    }

    @MainActor
    @Test func renamedFilesAndDeepFolderChangesBlockAReviewedDownloadSelection() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let direct = try make("Downloads/finished.pdf", in: home)
        let nested = try make("Downloads/folder/deep/asset", in: home)
        let report = try PersonalStorage.downloads.scan(home: home)
        let entries = try #require(report.groups[.downloads])
        try files.moveItem(at: direct, to: direct.deletingLastPathComponent().appendingPathComponent("renamed.pdf"))
        try Data("changed".utf8).write(to: nested, options: .atomic)
        let blocked = await UnifiedCleanup.move(entries, running: { [] }, trash: { _ in
            Issue.record("A stale selection reached Trash")
        })
        #expect(blocked.requested == 2 && blocked.moved == 0 && blocked.failures.count == 2)
    }

    private func fixtureHome() -> URL {
        files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func make(_ relative: String, in home: URL, data: Data = Data("fixture".utf8)) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func makeBackup(in home: URL, name: String, target: String, encrypted: Bool,
                            legacy: Bool = false, status: String = "finished", pageSize: Int = 4096) throws -> URL {
        let relative = "Library/Application Support/MobileSync/Backup/" + name
        let metadata: [(String, [String: Any])] = [
            ("Info.plist", ["Target Identifier": target, "Device Name": "Fixture iPhone", "Product Version": "18.5"]),
            ("Status.plist", ["SnapshotState": status, "Date": backupDate]),
            ("Manifest.plist", ["IsEncrypted": encrypted])
        ]
        for (name, fields) in metadata {
            let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
            _ = try make(relative + "/" + name, in: home, data: data)
        }
        if legacy {
            _ = try make(relative + "/Manifest.mbdb", in: home, data: Data("mbdb\u{5}\0".utf8))
        } else if encrypted {
            _ = try make(relative + "/Manifest.db", in: home, data: Data(repeating: 0xab, count: 48))
        } else {
            let index = home.appendingPathComponent(relative + "/Manifest.db")
            var db: OpaquePointer?
            let opened = sqlite3_open(index.path, &db)
            defer { sqlite3_close(db) }
            try #require(opened == SQLITE_OK)
            let schema = "PRAGMA page_size=\(pageSize); CREATE TABLE Files (fileID TEXT PRIMARY KEY);"
            try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        }
        _ = try make(relative + "/ab/abcdef0123456789abcdef0123456789abcdef01", in: home)
        return home.appendingPathComponent(relative, isDirectory: true)
    }
}
