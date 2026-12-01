import Foundation

struct InstallationReceipt: Codable, Equatable, Sendable {
    let bundleID: String
    let bundlePath: String
    let rootPath: String
    let rootDevice: Int64
    let rootInode: UInt64
}

struct AppRootScan: Sendable {
    struct RootIdentity: Equatable, Sendable { let device: Int64; let inode: UInt64 }
    var roots: [String: RootIdentity] = [:]
    var apps: [String: [InstallationReceipt]] = [:]
    var incomplete: Set<String> = []

    static func read(roots configured: [URL], optionalMissing: Set<String> = []) throws -> Self {
        var report = Self()
        let files = FileManager.default
        for root in Set(configured.map { $0.resolvingSymlinksInPath().standardizedFileURL }) {
            try Task.checkCancellation()
            guard let item = InventoryItem(url: root, directory: true) else {
                if !optionalMissing.contains(root.path) || files.fileExists(atPath: root.path) { report.incomplete.insert(root.path) }
                continue
            }
            let stamp = RootIdentity(device: Int64(item.device), inode: UInt64(item.inode))
            report.roots[root.path] = stamp
            var errors = false
            let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
            guard let walker = files.enumerator(at: root, includingPropertiesForKeys: keys,
                                               options: [.skipsHiddenFiles], errorHandler: { _, _ in errors = true; return true }) else {
                report.incomplete.insert(root.path); continue
            }
            var examined = 0
            for case let path as URL in walker {
                try Task.checkCancellation()
                examined += 1
                if examined > 150_000 { errors = true; break }
                if path.pathExtension.lowercased() == "app" {
                    walker.skipDescendants()
                    let url = path.resolvingSymlinksInPath().standardizedFileURL
                    guard let bundleID = bundleID(at: url) else {
                        if files.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path) { errors = true }
                        continue
                    }
                    report.apps[bundleID.lowercased(), default: []].append(.init(
                        bundleID: bundleID, bundlePath: url.path, rootPath: root.path,
                        rootDevice: stamp.device, rootInode: stamp.inode))
                } else {
                    guard let info = try? path.resourceValues(forKeys: Set(keys)) else { errors = true; walker.skipDescendants(); continue }
                    if info.isSymbolicLink == true || info.isPackage == true { walker.skipDescendants() }
                }
            }
            if errors { report.incomplete.insert(root.path) }
        }
        return report
    }

    static func bundleID(at url: URL) -> String? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let size = InventoryItem(url: plist)?.bytes, size > 0, size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              info["CFBundlePackageType"] as? String == "APPL",
              let id = info["CFBundleIdentifier"] as? String, CleanupCandidate.validBundleID(id) else { return nil }
        return id
    }
}

struct InstallHistory: Codable, Sendable {
    var known: [String: [InstallationReceipt]] = [:]
    var customRoots: [String] = []
    var lastRecorded: Date?

    mutating func record(_ scan: AppRootScan) {
        for (id, discovered) in scan.apps where !id.hasPrefix("com.apple.") && !id.hasPrefix("group.") {
            // An alias pointing to an untracked external volume cannot prove later removal.
            let apps = discovered.filter {
                URL(fileURLWithPath: $0.bundlePath).pathComponents.starts(with: URL(fileURLWithPath: $0.rootPath).pathComponents)
            }
            guard !apps.isEmpty else { continue }
            var unique = (known[id] ?? []).filter { prior in !apps.contains { $0.rootPath == prior.rootPath && $0.bundlePath == prior.bundlePath } }
            unique.append(contentsOf: apps)
            known[id] = unique.sorted { ($0.rootPath, $0.bundlePath) < ($1.rootPath, $1.bundlePath) }
        }
        lastRecorded = Date()
    }

    enum Status: Equatable { case untracked, installed, incomplete, removed }
    func status(for id: String, scan: AppRootScan, registered: [URL], running: Set<String>) -> Status {
        let id = id.lowercased()
        if (scan.apps[id]?.isEmpty == false) || running.contains(where: { $0.lowercased() == id || $0.lowercased().hasPrefix(id + ".helper") }) ||
            registered.contains(where: { AppRootScan.bundleID(at: $0)?.lowercased() == id }) { return .installed }
        guard let receipts = known[id], !receipts.isEmpty else { return .untracked }
        if receipts.contains(where: { AppRootScan.bundleID(at: URL(fileURLWithPath: $0.bundlePath))?.lowercased() == id }) { return .installed }
        guard scan.incomplete.isEmpty, receipts.allSatisfy({ r in
            guard let now = scan.roots[r.rootPath] else { return false }
            return r.rootDevice == now.device && r.rootInode == now.inode
        }) else { return .incomplete }
        return .removed
    }

    var roots: [URL] { InstalledApp.standardRoots + customRoots.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    var optionalRootPaths: Set<String> {
        Set(InstalledApp.standardRoots.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }).subtracting(customRoots)
    }
}

struct CleanupSpace: Sendable {
    let bytes: Int64
    let partial: Bool
    static func read(_ file: OrphanedAppDataItem) throws -> Self {
        try file.item.verify(in: file.root, directory: file.isDirectory, unchanged: true)
        var bytes: Int64 = 0, partial = false
        var seen: Set<InventoryItem.Identity> = []
        func count(_ path: URL) {
            var stat = Darwin.stat()
            guard lstat(path.path, &stat) == 0, stat.st_dev == file.item.device else { partial = true; return }
            guard (stat.st_mode & S_IFMT) == S_IFREG || (stat.st_mode & S_IFMT) == S_IFDIR else { return }
            guard seen.insert(.init(device: stat.st_dev, inode: stat.st_ino)).inserted else { return }
            bytes += Int64(stat.st_blocks) * 512
        }
        count(file.item.url)
        if file.isDirectory {
            if let walk = FileManager.default.enumerator(at: file.item.url, includingPropertiesForKeys: nil,
                options: [], errorHandler: { _, _ in partial = true; return true }) {
                for case let url as URL in walk {
                    try Task.checkCancellation()
                    var info = Darwin.stat()
                    if lstat(url.path, &info) != 0 || info.st_dev != file.item.device {
                        partial = true; walk.skipDescendants(); continue
                    }
                    if (info.st_mode & S_IFMT) == S_IFLNK { walk.skipDescendants(); continue }
                    if seen.count >= 100_000 { partial = true; break }
                    count(url)
                }
            } else { partial = true }
        }
        return Self(bytes: bytes, partial: partial)
    }
}

extension OrphanedAppDataGroup {
    func moveRecordedItem(_ file: OrphanedAppDataItem, history: InstallHistory, scan: AppRootScan,
                          registered: [URL], running: Set<String>, move: (URL) throws -> Void) throws {
        guard items.contains(where: { $0.id == file.id && $0.item.identity == file.item.identity }),
              history.status(for: bundleID, scan: scan, registered: registered, running: running) == .removed else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "A copy is installed, running, or its folder could not be verified. Refresh the list."])
        }
        try file.item.verify(in: file.root, directory: file.isDirectory, unchanged: true)
        try move(file.item.url)
    }
}
