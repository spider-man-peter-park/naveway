import Darwin
import Foundation

enum DirectoryCreationTime {
    // Some folders are restamped after creation via a Unix TimeInterval. Accept
    // only that precise conversion of the saved timestamp, never a time range.
    // Callers also verify the directory's volume and file ID.
    static func matches(_ saved: timespec, _ current: timespec) -> Bool {
        if saved.tv_sec == current.tv_sec && saved.tv_nsec == current.tv_nsec { return true }
        guard saved.tv_sec > 0, (0..<1_000_000_000).contains(saved.tv_nsec) else { return false }
        let timestamp = TimeInterval(saved.tv_sec) + TimeInterval(saved.tv_nsec) / 1_000_000_000
        let seconds = timestamp.rounded(.down)
        return Int(exactly: seconds) == current.tv_sec
            && Int((timestamp - seconds) * 1_000_000_000) == current.tv_nsec
    }
}

// A write generation changes even when an editor preserves the file's size and
// modification date. Unlike ctime, it is unaffected by permission changes.
enum FileWriteVersion: Codable, Equatable, Sendable {
    case generation(UInt32)
    case changeTime(seconds: Int, nanoseconds: Int)

    init(_ path: String, relativeTo directory: Int32 = AT_FDCWD, info: stat) {
        self.init(info: info) { attributes, reply, size in
            getattrlistat(directory, path, attributes, reply, size, UInt(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
        }
    }

    init(descriptor: Int32, info: stat) {
        self.init(info: info) { attributes, reply, size in
            fgetattrlist(descriptor, attributes, reply, size, UInt32(FSOPT_ATTR_CMN_EXTENDED))
        }
    }

    private init(info: stat, read: (UnsafeMutablePointer<attrlist>, UnsafeMutableRawPointer, Int) -> Int32) {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_GEN_COUNT | ATTR_CMN_FILEID)
        // Darwin packs attribute values on four-byte boundaries, including the file ID.
        struct Reply {
            var length: UInt32 = 0
            var returned = attribute_set_t()
            var generation: UInt32 = 0
            var fileID: (UInt32, UInt32) = (0, 0)
        }
        var reply = Reply()
        if read(&attributes, &reply, MemoryLayout<Reply>.size) == 0,
           reply.length == MemoryLayout<Reply>.size, reply.returned.commonattr == attributes.commonattr,
           withUnsafeBytes(of: reply.fileID, { $0.loadUnaligned(as: UInt64.self) }) == info.st_ino {
            self = .generation(reply.generation)
        } else {
            self = .changeTime(seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec)
        }
    }
}

// A directory's identity alone does not tell us whether a cached list of sibling files is still current.
struct DirectoryListingVersion: Equatable, Sendable {
    let identity: InventoryItem.Identity
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int
    private let changedSeconds: Int
    private let changedNanoseconds: Int

    init?(_ folder: URL) throws {
        guard let info = try InventoryItem.attributes(at: folder), info.st_mode & S_IFMT == S_IFDIR else { return nil }
        identity = .init(device: info.st_dev, inode: info.st_ino)
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

struct InventoryItem: Identifiable, Equatable, Sendable {
    let url: URL
    let isDirectory: Bool
    let device: dev_t
    let inode: ino_t
    let bytes: Int64
    let created: TimeInterval
    let modifiedSeconds: Int
    let lastAccessTime: TimeInterval
    var lastAccessSeconds: Int { Int(lastAccessTime.rounded(.down)) }
    let modifiedNanoseconds: Int
    let writeVersion: FileWriteVersion?
    var modifiedTime: TimeInterval { TimeInterval(modifiedSeconds) + TimeInterval(modifiedNanoseconds) / 1e9 }
    struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }
    var identity: Identity { Identity(device: device, inode: inode) }
    var id: URL { url }

    func matchesVersion(of other: Self) -> Bool {
        identity == other.identity && bytes == other.bytes && modifiedSeconds == other.modifiedSeconds
            && modifiedNanoseconds == other.modifiedNanoseconds
    }

    func matchesVersion(of info: stat) -> Bool {
        (info.st_mode & S_IFMT) == (isDirectory ? S_IFDIR : S_IFREG) &&
            info.st_dev == device && info.st_ino == inode && info.st_size == bytes &&
            info.st_mtimespec.tv_sec == modifiedSeconds && info.st_mtimespec.tv_nsec == modifiedNanoseconds
    }

    init?(url: URL, directory: Bool = false, requiresSingleLink: Bool = false) {
        var info = stat()
        guard lstat(url.path, &info) == 0, !requiresSingleLink || info.st_nlink == 1 else { return nil }
        self.init(url: url, directory: directory, info: info)
    }

    // A denied lookup must remain distinguishable from an absent or unsupported item.
    static func attributes(at url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        let failure = errno
        if failure == ENOENT { return nil }
        throw readFailure(failure, at: url)
    }

    init?(checking url: URL, directory: Bool? = nil, requiresSingleLink: Bool = false) throws {
        guard let info = try Self.attributes(at: url), !requiresSingleLink || info.st_nlink == 1 else { return nil }
        self.init(url: url, directory: directory ?? ((info.st_mode & S_IFMT) == S_IFDIR), info: info)
    }

    init?(url: URL, directory: Bool, info: stat, trackWrites: Bool = true) {
        guard (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) else { return nil }
        self.url = url
        isDirectory = directory
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        created = TimeInterval(info.st_birthtimespec.tv_sec) + TimeInterval(info.st_birthtimespec.tv_nsec) / 1e9
        lastAccessTime = TimeInterval(info.st_atimespec.tv_sec) + TimeInterval(info.st_atimespec.tv_nsec) / 1e9
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        writeVersion = !directory && trackWrites ? FileWriteVersion(url.path, info: info) : nil
    }

    private static func readFailure(_ code: Int32, at url: URL) -> CocoaError {
        guard code == EPERM || code == EACCES else {
            return CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let message = url.hasDirectoryPath ? "Naveway needs permission to open this folder."
            : "Naveway cannot read this file. Check its permissions in Finder and try again."
        return CocoaError(.fileReadNoPermission, userInfo: [
            NSFilePathErrorKey: url.path, NSLocalizedDescriptionKey: message
        ])
    }

    func verifyWriteVersion(against attributes: stat? = nil) throws {
        guard let writeVersion else { return }
        guard let info = try attributes ?? Self.attributes(at: url), matchesVersion(of: info),
              writeVersion == FileWriteVersion(url.path, info: info) else {
            throw TrashRecovery.Failure.reviewedItemChanged
        }
    }

    func verifyReadable() throws {
        // A successful metadata lookup does not imply permission to read a file or traverse a folder.
        guard Darwin.access(url.path, isDirectory ? R_OK | X_OK : R_OK) == 0 else {
            throw Self.readFailure(errno, at: url)
        }
    }

    func openForReading() throws -> FileHandle {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.readFailure(errno, at: url) }
        var info = stat()
        guard !isDirectory, fstat(descriptor, &info) == 0, matchesVersion(of: info) else {
            Darwin.close(descriptor)
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSFilePathErrorKey: url.path,
                NSLocalizedDescriptionKey: "The file changed while opening it. Rescan before cleaning up."
            ])
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func verify(in root: URL, directory: Bool, unchanged: Bool = false, requiresSingleLink: Bool = false) throws {
        try verify(in: root, directory: directory, matching: unchanged ? .metadata : .identity,
                   requiresSingleLink: requiresSingleLink)
    }

    // A displayed preview must still describe these bytes, even after an editor
    // rewrites the same inode and restores its size and modification date.
    func verifyReviewed(in root: URL, directory: Bool = false, requiresSingleLink: Bool = false) throws {
        try verify(in: root, directory: directory, matching: .review, requiresSingleLink: requiresSingleLink)
    }

    private enum Match { case identity, metadata, review }

    private func verify(in root: URL, directory: Bool, matching: Match, requiresSingleLink: Bool) throws {
        let expected = Self.physicalSystemPath(url)
        let parent = Self.physicalSystemPath(root).pathComponents
        guard expected.pathComponents.starts(with: parent),
              expected.pathComponents.count > parent.count,
              let current = try Self.currentItem(at: url, directory: directory, requiresSingleLink: requiresSingleLink),
              matching == .identity ? current.identity == identity : current.matchesVersion(of: self),
              matching != .review || current.writeVersion == writeVersion else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "The item or its location changed. Refresh the list before moving it to Trash."])
        }
    }

    func finderSelectionURL() throws -> URL {
        try Self.finderSelectionURL(at: url, directory: isDirectory, identity: identity)
    }

    static func finderSelectionURL(at url: URL, directory: Bool, identity: Identity) throws -> URL {
        guard let current = try currentItem(at: url, directory: directory, requiresSingleLink: false),
              current.identity == identity else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "Naveway could not verify this item. Refresh the list before showing it in Finder."])
        }
        return url
    }

    private static func currentItem(at url: URL, directory: Bool, requiresSingleLink: Bool) throws -> Self? {
        let canonical = Self.physicalSystemPath(url.resolvingSymlinksInPath())
        guard canonical.path == Self.physicalSystemPath(url).path else { return nil }
        do {
            return try InventoryItem(checking: canonical, directory: directory, requiresSingleLink: requiresSingleLink)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw error
        } catch {
            return nil
        }
    }

    static func physicalSystemPath(_ url: URL) -> URL {
        let url = url.standardizedFileURL
        // Foundation can shorten these macOS root paths while FileManager enumerates their physical paths.
        guard let name = url.pathComponents.dropFirst().first, ["etc", "tmp", "var"].contains(name) else { return url }
        return URL(fileURLWithPath: "/private" + url.path, isDirectory: url.hasDirectoryPath)
    }
}

struct StorageReport: Sendable {
    let scannedAt: Date
    let folders: ComparisonFolders
    private(set) var exclusions = FolderScanExclusions()
    var cloudFilesSkipped: Int { exclusions.cloud }
    var count = 0
    var bytes: Int64 = 0
    var unreadable = 0
    private(set) var firstDeniedPath: URL?
    var largest: [InventoryItem] = []

    private mutating func skipped(_ url: URL, error: Error) {
        unreadable += 1
        if firstDeniedPath == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
            firstDeniedPath = url
        }
    }

    struct Progress: Sendable {
        let folder: URL
        let files: Int
        let matches: Int
    }

    static let largeFileThreshold: Int64 = 50_000_000

    static func scan(_ root: URL, limit: Int = 100, largerThan minimum: Int64? = nil, now: Date = Date(),
                     progress: (@Sendable (Progress) -> Void)? = nil) throws -> Self {
        guard let folder = try InventoryItem(checking: root, directory: true) else {
            throw ComparisonFolders.Failure.invalid
        }
        return try scan(in: ComparisonFolders(scannedFolder: folder), limit: limit, largerThan: minimum,
                        now: now, progress: progress)
    }

    static func scan(in folders: ComparisonFolders, limit: Int = 100, largerThan minimum: Int64? = largeFileThreshold,
                     now: Date = Date(), progress: (@Sendable (Progress) -> Void)? = nil) throws -> Self {
        guard !folders.items.isEmpty else { throw ComparisonFolders.Failure.invalid }
        var result = Self(scannedAt: now, folders: folders)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isPackageKey]
        var nextUpdate = ContinuousClock.now
        for folder in folders.items {
            try Task.checkCancellation()
            try folders.verifyRoot(folder)
            let root = folder.url
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                    result.skipped(url, error: error)
                    return !Task.isCancelled
                }) else { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: root.path]) }
            for case let url as URL in walk {
                try Task.checkCancellation()
                if let progress, ContinuousClock.now >= nextUpdate {
                    progress(Progress(folder: url.deletingLastPathComponent(), files: result.count, matches: result.largest.count))
                    nextUpdate = .now + .milliseconds(180)
                }
                let item: InventoryItem
                do {
                    let values = try url.resourceValues(forKeys: keys)
                    guard values.isSymbolicLink != true, values.isRegularFile == true,
                          let info = try InventoryItem.attributes(at: url),
                          let file = InventoryItem(url: url, directory: false, info: info,
                              trackWrites: minimum.map { info.st_size > $0 } ?? (limit > 0)) else { continue }
                    if minimum != nil || limit > 0 { try folders.checks.check(url, under: root, info: info) }
                    item = file
                } catch let reason as FolderScanExclusions.Reason {
                    result.exclusions.record(reason)
                    continue
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result.skipped(url, error: error)
                    continue
                }
                guard item.bytes <= Int64.max - result.bytes else { throw CocoaError(.fileReadTooLarge) }
                result.count += 1
                result.bytes += item.bytes
                if let minimum {
                    if item.bytes > minimum { result.largest.append(item) }
                    continue
                }
                if limit > 0, result.largest.count < limit || item.bytes >= (result.largest.last?.bytes ?? 0) {
                    let index = result.largest.firstIndex {
                        $0.bytes < item.bytes || ($0.bytes == item.bytes && $0.url.path > item.url.path)
                    } ?? result.largest.endIndex
                    result.largest.insert(item, at: index)
                    if result.largest.count > limit { result.largest.removeLast() }
                }
            }
        }
        try Task.checkCancellation()
        for folder in folders.items { try folders.verifyRoot(folder) }
        if minimum != nil {
            result.largest.sort { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
        }
        try Task.checkCancellation()
        return result
    }

    static func isLocalFile(_ url: URL, info: stat) -> Bool {
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
        // Large cloud placeholders can report the full length without occupying that much local storage.
        guard info.st_size > largeFileThreshold, info.st_blocks < (largeFileThreshold + 511) / 512 else { return true }
        return !url.deletingLastPathComponent().pathComponents.contains { component in
            let name = component.lowercased()
            return ["onedrive", "dropbox"].contains { name == $0 || name.hasPrefix($0 + "-") || name.hasPrefix($0 + " ") }
        }
    }
}

struct InstalledApp: Identifiable, Sendable {
    let file: InventoryItem
    let root: URL
    let name: String
    let version: String
    let bundleID: String?
    var id: URL { file.url }
    var systemApp: Bool { root.path.hasPrefix("/System/") || file.url.path.hasPrefix("/System/") }

    static var standardRoots: [URL] {
        [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    struct Inventory: Sendable {
        let apps: [InstalledApp]
        let incomplete: Int
        let deniedFolder: URL?

        func matching(_ query: String) -> [InstalledApp] {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !search.isEmpty else { return apps }
            return apps.filter {
                $0.name.localizedStandardContains(search) || $0.file.url.path.localizedStandardContains(search)
                    || $0.bundleID?.localizedStandardContains(search) == true
            }
        }
    }

    static func scan(in roots: [URL], optionalMissing: Set<String> = []) throws -> Inventory {
        var entries: [Self] = []
        var seen: Set<InventoryItem.Identity> = []
        let report = try AppRootScan.read(roots: roots, optionalMissing: optionalMissing) { root, url, info in
            // Copy protection follows known aliases. The app list only offers actions for physical bundles.
            guard let file = InventoryItem(url: url, directory: true),
                  seen.insert(file.identity).inserted else { return }
            entries.append(Self(file: file, root: root, name: url.deletingPathExtension().lastPathComponent,
                                version: info?.version ?? "—", bundleID: info?.identifier))
        }
        try Task.checkCancellation()
        entries.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.file.url.path < $1.file.url.path : order == .orderedAscending
        }
        return Inventory(apps: entries, incomplete: report.incomplete.count, deniedFolder: report.firstDeniedPath)
    }

    static func discover(in roots: [URL] = standardRoots) -> [Self] {
        (try? scan(in: roots).apps) ?? []
    }
}
