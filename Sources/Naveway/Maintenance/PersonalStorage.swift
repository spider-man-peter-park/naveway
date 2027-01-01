import Darwin
import Foundation
import os

enum PersonalStorage: String, Identifiable, Sendable {
    case downloads = "Downloads"
    case deviceBackups = "Local Device Backups"

    var id: Self { self }
    var group: UnifiedCleanup.Group { self == .downloads ? .downloads : .deviceBackups }

    func folder(in home: URL) -> URL {
        let relative = self == .downloads ? "Downloads" : "Library/Application Support/MobileSync/Backup"
        return home.appendingPathComponent(relative, isDirectory: true).standardizedFileURL
    }

    func scan(home: URL, foundFolder: (FinderNavigation.Folder) -> Void = { _ in }) throws -> UnifiedCleanup {
        let root = folder(in: home)
        guard root.resolvingSymlinksInPath().path == root.path else {
            throw FinderNavigation.FinderFailure.folderChanged
        }
        let urls: [URL]
        let directory: InventoryItem
        do {
            guard let item = try InventoryItem(checking: root) else {
                return UnifiedCleanup(groups: [:], unreadable: 0, limitedAppResults: false)
            }
            guard item.isDirectory else { throw FinderNavigation.FinderFailure.folderChanged }
            directory = item
            // Keep the directory's identity even if listing its children needs additional access.
            foundFolder(FinderNavigation.Folder(url: root, identity: directory.identity))
            urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw FinderNavigation.FinderFailure.folderChanged
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            let message = self == .downloads
                ? "Naveway could not read Downloads. Check Downloads Folder access in System Settings, then rescan."
                : "Naveway could not read local backups. Open the backup folder in Finder to review access."
            throw CocoaError(.fileReadNoPermission, userInfo: [NSLocalizedDescriptionKey: message])
        }

        var entries: [UnifiedCleanup.Entry] = []
        var reviewOnly: [UnifiedCleanup.FinderItem] = []
        var unreadable = 0
        let progress = DownloadedItem.ProgressFiles()
        for child in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            try Task.checkCancellation()
            let url = root.appendingPathComponent(child.lastPathComponent)
            let item: InventoryItem
            do {
                guard let found = try InventoryItem(checking: url, directory: self == .downloads ? nil : true) else { continue }
                item = found
            } catch let error as CocoaError where error.code == .fileReadNoPermission {
                unreadable += 1
                continue
            }
            do {
                switch self {
                case .downloads:
                    let download = try DownloadedItem.scan(item, in: directory, progress: progress)
                    entries.append(.init(source: .download(download), reason: download.directory == nil
                                         ? "Downloaded File" : "Downloaded Folder"))
                case .deviceBackups:
                    if let backup = try LocalDeviceBackup.scan(url, in: root) {
                        entries.append(.init(source: .deviceBackup(backup), reason: backup.archived ? "Archived Backup" : "Device Backup"))
                    } else {
                        reviewOnly.append(.init(item: item, reason: "Naveway could not verify this folder as a completed device backup."))
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch let error as CocoaError where error.code == .fileReadNoPermission {
                unreadable += 1
                reviewOnly.append(.init(item: item, reason: "Naveway could not read all files in this item. Check access before rescanning."))
            }
            catch { reviewOnly.append(.init(item: item, reason: error.localizedDescription)) }
        }

        guard (try? directory.finderSelectionURL()) != nil else { throw FinderNavigation.FinderFailure.folderChanged }
        return UnifiedCleanup(groups: entries.isEmpty ? [:] : [group: entries], unreadable: unreadable,
                              limitedAppResults: false, finderItems: reviewOnly)
    }
}

struct DownloadedItem: Sendable {
    private static let progressExtensions = ["download", "crdownload", "part", "partial", "aria2", "filepart", "opdownload"]

    // Share a directory listing within a scan or preflight, never across individual moves.
    struct ProgressFiles: Sendable {
        enum Scope: Hashable, Sendable {
            case downloads, homebrew

            private static let homebrewExtensions = progressExtensions + ["incomplete", "tmp", "lock"]
            var extensions: [String] { self == .homebrew ? Self.homebrewExtensions : progressExtensions }
        }

        private struct Directory: Hashable {
            let folder: URL
            let scope: Scope
        }

        private struct Listing {
            let version: DirectoryListingVersion
            let names: Set<String>
        }

        private let destinations = OSAllocatedUnfairLock(initialState: [Directory: Listing]())

        static func targets(in names: [String], scope: Scope = .downloads) -> Set<String> {
            let extensions = scope.extensions
            return Set(names.compactMap { name in
                let path = name as NSString
                return extensions.contains(path.pathExtension.lowercased()) ? path.deletingPathExtension : nil
            })
        }

        func check(_ url: URL, scope: Scope = .downloads, expectedRoot: InventoryItem.Identity? = nil) throws {
            let folder = url.deletingLastPathComponent()
            let key = Directory(folder: folder, scope: scope)
            let names: Set<String>
            guard let version = try DirectoryListingVersion(folder) else { throw changedFolder() }
            if let expectedRoot, version.identity != expectedRoot { throw changedFolder() }
            if let cached = destinations.withLock({ $0[key] }), cached.version == version {
                names = cached.names
            } else {
                let sensitive = try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                if sensitive?.volumeSupportsCaseSensitiveNames == false {
                    // The exact lstat checks below already cover every case on this volume.
                    names = []
                } else {
                    names = Self.targets(in: try FileManager.default.contentsOfDirectory(atPath: folder.path), scope: scope)
                }
                // On case-sensitive volumes, exact suffix probes miss newly added mixed-case markers.
                guard try DirectoryListingVersion(folder) == version else { throw changedFolder() }
                destinations.withLock { $0[key] = Listing(version: version, names: names) }
            }
            if names.contains(url.lastPathComponent) { throw unfinishedDownload(scope) }
            try requireNoProgressFile(beside: url, scope: scope)
        }

        private func changedFolder() -> CocoaError {
            CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "The item or its location changed. Refresh the list before moving it to Trash."])
        }
    }

    let item: InventoryItem
    let root: FinderNavigation.Folder
    let directory: ReviewedDirectory?

    static func scan(_ item: InventoryItem, in parent: InventoryItem, progress: ProgressFiles) throws -> Self {
        let root = FinderNavigation.Folder(url: parent.url, identity: parent.identity)
        try requireFinishedName(item.url.lastPathComponent)
        try progress.check(item.url, expectedRoot: root.identity)
        if let directory = try ReviewedDirectory.scan(item.url, in: root.url, validateName: { try requireFinishedName($0) }) {
            return Self(item: directory.item, root: root, directory: directory)
        }
        try item.verify(in: root.url, directory: false, unchanged: true)
        return Self(item: item, root: root, directory: nil)
    }

    func verifyReady(progress: ProgressFiles) throws {
        try Self.requireFinishedName(item.url.lastPathComponent)
        if let directory { try directory.verifyReady() }
        else { try item.verify(in: root.url, directory: false, unchanged: true) }
        try progress.check(item.url, expectedRoot: root.identity)
    }

    static func isProgressName(_ name: String) -> Bool {
        progressExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static func requireFinishedName(_ name: String) throws {
        if isProgressName(name) { throw unfinishedDownload() }
    }

    // A downloader can allocate the final file or directory while tracking progress in a sibling.
    private static func requireNoProgressFile(beside url: URL, scope: ProgressFiles.Scope) throws {
        var info = stat()
        for suffix in scope.extensions {
            if lstat(url.path + "." + suffix, &info) == 0 { throw unfinishedDownload(scope) }
            guard errno == ENOENT || errno == ENAMETOOLONG else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                    "The item or its location changed. Refresh the list before moving it to Trash."])
            }
        }
    }

    private static func unfinishedDownload(_ scope: ProgressFiles.Scope = .downloads) -> CocoaError {
        CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
            scope == .homebrew
                ? "A Homebrew progress or lock file is present. Wait for the download to finish, then rescan."
                : "This item contains an unfinished download. Wait for the download to finish, then rescan."])
    }
}
