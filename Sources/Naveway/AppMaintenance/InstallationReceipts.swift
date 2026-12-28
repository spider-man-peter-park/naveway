import Foundation

struct InstallationReceipt: Codable, Equatable, Sendable {
    let bundleID: String
    let bundlePath: String
    let rootPath: String
    let rootDevice: Int64
    let rootInode: UInt64
}

struct AppRootScan: Sendable {
    struct BundleInfo: Sendable { let identifier: String; let version: String? }
    struct RootIdentity: Equatable, Sendable { let device: Int64; let inode: UInt64 }
    var roots: [String: RootIdentity] = [:]
    var apps: [String: [InstallationReceipt]] = [:]
    var incomplete: Set<String> = []
    var firstDeniedPath: URL?

    static func read(roots configured: [URL], optionalMissing: Set<String> = [], recursive: Bool = true,
                     visit: (URL, URL, BundleInfo?) -> Void = { _, _, _ in }) throws -> Self {
        var report = Self()
        let files = FileManager.default
        let roots = Set(configured.map { $0.resolvingSymlinksInPath().standardizedFileURL })
        for root in roots.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            func failed(_ path: URL, _ error: Error) {
                report.incomplete.insert(root.path)
                if report.firstDeniedPath == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                    report.firstDeniedPath = path
                }
            }
            let item: InventoryItem
            do {
                guard let folder = try InventoryItem(checking: root, directory: true) else {
                    if try !optionalMissing.contains(root.path) || InventoryItem.attributes(at: root) != nil {
                        report.incomplete.insert(root.path)
                    }
                    continue
                }
                item = folder
            } catch {
                failed(root, error)
                continue
            }
            let stamp = RootIdentity(device: Int64(item.device), inode: UInt64(item.inode))
            report.roots[root.path] = stamp
            let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
            let options: FileManager.DirectoryEnumerationOptions = recursive ? [.skipsHiddenFiles]
                : [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            guard let walker = files.enumerator(at: root, includingPropertiesForKeys: keys,
                                               options: options, errorHandler: { path, error in
                                                   failed(path, error)
                                                   return true
                                               }) else {
                report.incomplete.insert(root.path); continue
            }
            var examined = 0
            for case let path as URL in walker {
                try Task.checkCancellation()
                examined += 1
                if examined > 150_000 { report.incomplete.insert(root.path); break }
                if path.pathExtension.lowercased() == "app" {
                    walker.skipDescendants()
                    let url = path.resolvingSymlinksInPath().standardizedFileURL
                    let bundleID: String
                    do {
                        guard let info = try checkedInfo(at: url, forInventory: true) else { continue }
                        bundleID = info.identifier
                        visit(root, path, info)
                    } catch {
                        visit(root, path, nil)
                        failed(url.appendingPathComponent("Contents", isDirectory: true), error)
                        continue
                    }
                    report.apps[bundleID.lowercased(), default: []].append(.init(
                        bundleID: bundleID, bundlePath: url.path, rootPath: root.path,
                        rootDevice: stamp.device, rootInode: stamp.inode))
                } else {
                    do {
                        let info = try path.resourceValues(forKeys: Set(keys))
                        if info.isSymbolicLink == true || info.isPackage == true { walker.skipDescendants() }
                    } catch {
                        failed(path, error)
                        walker.skipDescendants()
                    }
                }
            }
        }
        return report
    }

    static func bundleID(at url: URL, forInventory: Bool = false) -> String? {
        try? checkedBundleID(at: url, forInventory: forInventory)
    }

    // Only a missing app path proves absence. Denied access or damaged metadata leaves its status unknown.
    static func checkedBundleID(at url: URL, forInventory: Bool = false) throws -> String? {
        try checkedInfo(at: url, forInventory: forInventory)?.identifier
    }

    private static func checkedInfo(at url: URL, forInventory: Bool) throws -> BundleInfo? {
        guard try InventoryItem.attributes(at: url) != nil else { return nil }
        let plist = url.appendingPathComponent("Contents/Info.plist")
        let invalid = CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: plist.path])
        guard let item = try InventoryItem(checking: plist, directory: false),
              item.bytes > 0, item.bytes <= 4 * 1024 * 1024 else { throw invalid }
        let file = try item.openForReading()
        defer { try? file.close() }
        guard let data = try file.read(upToCount: Int(item.bytes) + 1), data.count == item.bytes,
              let current = try InventoryItem(checking: plist, directory: false), current.matchesVersion(of: item),
              let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let type = info["CFBundlePackageType"] as? String,
              let id = info["CFBundleIdentifier"] as? String else { throw invalid }
        let version = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap {
            (info[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
        let result = BundleInfo(identifier: id, version: version)
        if type == "APPL", CleanupCandidate.validBundleID(id) { return result }
        // Image Capture has a legacy identifier and Passwords is an XPC app.
        // Count these in inventory only. Apple IDs never create cleanup receipts.
        guard forInventory, id.hasPrefix("com.apple."), type == "APPL" || type == "XPC!",
              CleanupCandidate.validBundleID(id.replacingOccurrences(of: "_", with: "-")) else { throw invalid }
        return result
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
    static func protects(_ id: String, running bundleID: String) -> Bool {
        let application = id.lowercased()
        let process = bundleID.lowercased()
        return process == application || process.hasPrefix(application + ".helper")
    }

    func status(for id: String, scan: AppRootScan, registered: [URL], running: Set<String>) -> Status {
        let id = id.lowercased()
        if scan.apps[id]?.isEmpty == false || running.contains(where: { Self.protects(id, running: $0) }) { return .installed }
        let receipts = known[id] ?? []
        var uncertain = !scan.incomplete.isEmpty
        for location in Set(registered + receipts.map({ URL(fileURLWithPath: $0.bundlePath) })) {
            do {
                if try AppRootScan.checkedBundleID(at: location)?.lowercased() == id { return .installed }
            } catch { uncertain = true }
        }
        guard !receipts.isEmpty else { return .untracked }
        guard !uncertain, receipts.allSatisfy({ r in
            guard let scanned = scan.roots[r.rootPath],
                  r.rootDevice == scanned.device && r.rootInode == scanned.inode,
                  let current = InventoryItem(url: URL(fileURLWithPath: r.rootPath), directory: true) else { return false }
            return Int64(current.device) == scanned.device && UInt64(current.inode) == scanned.inode
        }) else { return .incomplete }
        return .removed
    }

    var roots: [URL] { InstalledApp.standardRoots + customRoots.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    var optionalRootPaths: Set<String> {
        Set(InstalledApp.standardRoots.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }).subtracting(customRoots)
    }
}

struct ReviewedLeftover: Sendable, Identifiable {
    var id: URL { file.id }
    let file: OrphanedAppDataItem
    let logicalBytes: Decimal
    let allocatedBytes: Decimal
    let directory: ReviewedDirectory?

    init(_ file: OrphanedAppDataItem) throws {
        try Task.checkCancellation()
        try file.item.verify(in: file.root, directory: file.isDirectory, unchanged: true)
        try file.item.verifyReadable()
        self.file = file
        if file.isDirectory {
            guard let snapshot = try ReviewedDirectory.scan(file.id, in: file.root),
                  snapshot.item.matchesVersion(of: file.item) else { throw Self.changed() }
            directory = snapshot
            logicalBytes = snapshot.logicalBytes
            allocatedBytes = snapshot.allocatedBytes
        } else {
            var info = Darwin.stat()
            guard lstat(file.id.path, &info) == 0, file.item.matchesVersion(of: info) else { throw Self.changed() }
            directory = nil
            logicalBytes = Decimal(file.item.bytes)
            allocatedBytes = Decimal(Int64(info.st_blocks)) * 512
        }
    }

    private static func changed() -> CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
            "The item or its location changed. Refresh the list before moving it to Trash."])
    }

    func verifyReady() throws {
        try file.item.verify(in: file.root, directory: file.isDirectory, unchanged: true)
        try file.item.verifyReadable()
        try directory?.verifyReady()
        try Task.checkCancellation()
    }
}

extension OrphanedAppDataGroup {
    func moveRecordedItem<Result>(_ review: ReviewedLeftover, history: InstallHistory, scan: AppRootScan,
                                  registered: [URL], running: Set<String>, move: (URL) throws -> Result) throws -> Result {
        let file = review.file
        guard items.contains(where: { $0.id == file.id && $0.item.matchesVersion(of: file.item) }),
              history.status(for: bundleID, scan: scan, registered: registered, running: running) == .removed else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "A copy is installed, running, or its folder could not be verified. Refresh the list."])
        }
        try review.verifyReady()
        return try move(file.item.url)
    }
}
