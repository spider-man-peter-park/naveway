import Foundation
import os

struct FolderScanExclusions: Sendable {
    private(set) var unfinished = 0
    private(set) var cloud = 0
    var isEmpty: Bool { unfinished == 0 && cloud == 0 }

    enum Reason: String, LocalizedError {
        case unfinished = "This item contains an unfinished download. Wait for the download to finish, then rescan."
        case cloud = "This file may be stored in the cloud. Download it to this Mac, then rescan."
        var errorDescription: String? { rawValue }
    }

    mutating func record(_ reason: Reason) {
        switch reason {
        case .unfinished: unfinished += 1
        case .cloud: cloud += 1
        }
    }
}

// The same folder can be checked hundreds of times during a single comparison or preflight.
struct FolderFileChecks: Sendable {
    private struct Version: Equatable {
        let identity: InventoryItem.Identity
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ folder: URL) throws {
            guard let info = try InventoryItem.attributes(at: folder), info.st_mode & S_IFMT == S_IFDIR
            else { throw ComparisonFolders.Failure.changed }
            identity = .init(device: info.st_dev, inode: info.st_ino)
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Markers {
        let version: Version
        let names: Set<String>
        let caseSensitive: Bool

        init(in folder: URL, version: Version) throws {
            self.version = version
            let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            let targets = DownloadedItem.ProgressFiles.targets(in: entries)
            caseSensitive = targets.isEmpty || (try? folder.resourceValues(
                forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true
            names = caseSensitive ? targets : Set(targets.map { $0.folding(options: .caseInsensitive, locale: nil) })
        }

        func contains(_ name: String) -> Bool {
            names.contains(caseSensitive ? name : name.folding(options: .caseInsensitive, locale: nil))
        }
    }

    private let listings = OSAllocatedUnfairLock(initialState: [URL: Markers]())

    private func markers(in directory: URL) throws -> Markers {
        let version = try Version(directory)
        if let known = listings.withLock({ $0[directory] }), version == known.version { return known }
        // Keep disk reads outside the lock. A marker can appear even after the review opens.
        let fresh = try Markers(in: directory, version: version)
        guard try Version(directory) == version else { throw ComparisonFolders.Failure.changed }
        listings.withLock {
            if $0.count >= 256 { $0.removeAll(keepingCapacity: true) }
            $0[directory] = fresh
        }
        return fresh
    }

    func check(_ file: URL, under root: URL, info: stat) throws {
        guard StorageReport.isLocalFile(file, info: info) else { throw FolderScanExclusions.Reason.cloud }
        let base = InventoryItem.physicalSystemPath(root).pathComponents
        var current = InventoryItem.physicalSystemPath(file)
        let components = current.pathComponents
        guard components.starts(with: base) else { throw ComparisonFolders.Failure.changed }
        // A sibling progress marker can protect a whole subtree. Never list above a selected root.
        for name in components.dropFirst(base.count).reversed() {
            try Task.checkCancellation()
            current.deleteLastPathComponent()
            if DownloadedItem.isProgressName(name) { throw FolderScanExclusions.Reason.unfinished }
            if try markers(in: current).contains(name) { throw FolderScanExclusions.Reason.unfinished }
        }
        if DownloadedItem.isProgressName(root.lastPathComponent) { throw FolderScanExclusions.Reason.unfinished }
    }
}
