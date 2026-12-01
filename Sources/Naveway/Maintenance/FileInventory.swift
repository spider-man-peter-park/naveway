import Darwin
import Foundation

struct InventoryItem: Identifiable, Equatable, Sendable {
    let url: URL
    let device: dev_t
    let inode: ino_t
    let bytes: Int64
    let modifiedSeconds: Int
    let lastAccessSeconds: Int
    let modifiedNanoseconds: Int
    struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }
    var identity: Identity { Identity(device: device, inode: inode) }
    var id: URL { url }

    init?(url: URL, directory: Bool = false) {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) else { return nil }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        lastAccessSeconds = info.st_atimespec.tv_sec
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
    }

    func openForReading() throws -> FileHandle {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_dev == device, info.st_ino == inode, info.st_size == bytes,
              info.st_mtimespec.tv_sec == modifiedSeconds,
              info.st_mtimespec.tv_nsec == modifiedNanoseconds else {
            Darwin.close(descriptor)
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSFilePathErrorKey: url.path,
                NSLocalizedDescriptionKey: "The file changed while opening it. Rescan before cleaning up."
            ])
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func verify(in root: URL, directory: Bool, unchanged: Bool = false) throws {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let parent = root.standardizedFileURL
        guard canonical.path == url.standardizedFileURL.path,
              canonical.pathComponents.starts(with: parent.pathComponents),
              canonical.pathComponents.count > parent.pathComponents.count,
              let current = InventoryItem(url: canonical, directory: directory),
              current.identity == identity,
              !unchanged || current.bytes == bytes
                && current.modifiedSeconds == modifiedSeconds
                && current.modifiedNanoseconds == modifiedNanoseconds else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "The item or its location changed. Refresh the list before moving it to Trash."])
        }
    }
}

struct StorageReport: Sendable {
    var count = 0
    var bytes: Int64 = 0
    var unreadable = 0
    var largest: [InventoryItem] = []

    static func scan(_ root: URL, limit: Int = 100, largerThan minimum: Int64? = nil) throws -> Self {
        var result = Self()
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .isPackageKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                result.unreadable += 1
                return true
            }) else { throw CocoaError(.fileReadNoPermission) }
        for case let url as URL in walk {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                result.unreadable += 1
                continue
            }
            guard values.isSymbolicLink != true, values.isRegularFile == true,
                  let item = InventoryItem(url: url) else { continue }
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
        if minimum != nil {
            result.largest.sort { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
        }
        return result
    }
}

struct InstalledApp: Identifiable, Sendable {
    let file: InventoryItem
    let root: URL
    let name: String
    let version: String
    let bundleID: String?
    var id: URL { file.url }
    var systemApp: Bool { root.path.hasPrefix("/System/") }

    static var standardRoots: [URL] {
        [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    static func discover(in roots: [URL] = standardRoots) -> [Self] {
        let files = FileManager.default
        return roots.flatMap { root -> [Self] in
            let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
            let children = (try? files.contentsOfDirectory(at: canonicalRoot, includingPropertiesForKeys: nil,
                                                           options: .skipsHiddenFiles)) ?? []
            return children.compactMap { url in
                guard url.pathExtension.lowercased() == "app", let file = InventoryItem(url: url, directory: true) else { return nil }
                let bundle = Bundle(url: url)
                let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                return Self(file: file, root: canonicalRoot, name: url.deletingPathExtension().lastPathComponent,
                            version: version ?? "—", bundleID: bundle?.bundleIdentifier)
            }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
