import Darwin
import Foundation

struct SharedSystemCleanupFile: Sendable {
    enum Kind: String, Sendable {
        case cache = "Shared Cache (7+ days)"
        case report = "Archived Diagnostic Report"
        case rotatedLog = "Rotated Shared Log"
    }

    let item: InventoryItem
    let root: URL
    let location: SharedStorageLocation
    let kind: Kind
    private let bundleID: String?

    static func scan(volume: URL, now: Date = Date()) throws -> UnifiedCleanup {
        var files: [Self] = []
        let readings = try SharedStorageReading.scan(volume: volume) { location, root, url, info in
            // InventoryItem uses Foundation's path representation, including its standard system aliases.
            let root = root.resolvingSymlinksInPath().standardizedFileURL
            let url = url.resolvingSymlinksInPath().standardizedFileURL
            if let file = candidate(location, root: root, url: url, info: info, now: now) { files.append(file) }
        }
        let inspected = Set(readings.compactMap { reading -> SharedStorageLocation? in
            switch reading.state {
            case .measured, .partial, .partialPermissions: reading.location
            case .missing, .permissionDenied, .unreadable: nil
            }
        })
        let eligible = files.filter { inspected.contains($0.location) }.sorted {
            if $0.item.bytes != $1.item.bytes { return $0.item.bytes > $1.item.bytes }
            return $0.item.url.path < $1.item.url.path
        }
        let groups = Dictionary(grouping: eligible) { $0.kind == .cache ? UnifiedCleanup.Group.systemCaches : .systemLogs }
            .mapValues { files in files.map { UnifiedCleanup.Entry(source: .sharedSystem($0), reason: $0.kind.rawValue) } }
        let unreadable = readings.filter { reading in
            [.partialPermissions, .permissionDenied, .unreadable].contains(reading.state)
        }.count
        let partiallyScanned = readings.contains { $0.state == .partial || $0.state == .partialPermissions }
        return UnifiedCleanup(groups: groups, unreadable: unreadable, limitedAppResults: false,
                              limitedSharedResults: partiallyScanned)
    }

    func verifyReady(running: [String], now: Date = Date()) throws {
        if let bundleID { try CleanupCandidate.requireAppsClosed([bundleID], running: running) }
        try item.verify(in: root, directory: false, unchanged: true, requiresSingleLink: true)
        var info = stat()
        guard lstat(item.url.path, &info) == 0,
              Self.candidate(location, root: root, url: item.url, info: info, now: now) != nil else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "This shared item no longer meets the cleanup rules. Rescan and try again."])
        }

        var process: pid_t = 0
        let flags = UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY)
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, item.url.path, flags,
                                     &process, Int32(MemoryLayout<pid_t>.size))
        guard bytes == 0 else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "This shared file is open or its use could not be checked. Close the associated app and rescan."])
        }
        try item.verify(in: root, directory: false, unchanged: true, requiresSingleLink: true)
    }

    private static func candidate(_ location: SharedStorageLocation, root: URL, url: URL, info: stat, now: Date) -> Self? {
        let owner = geteuid()
        guard owner != 0, info.st_uid == owner, info.st_nlink == 1, info.st_size > 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) == 0 else {
            return nil
        }
        let rootComponents = root.pathComponents
        let path = url.pathComponents
        guard path.starts(with: rootComponents), path.count > rootComponents.count else { return nil }
        let relative = path.dropFirst(rootComponents.count)
        let name = url.lastPathComponent.lowercased()
        guard let kind = classify(location, components: relative, name: name, info: info, now: now),
              url.resolvingSymlinksInPath().path == url.path,
              access(url.deletingLastPathComponent().path, W_OK | X_OK) == 0,
              let item = InventoryItem(url: url, requiresSingleLink: true),
              item.device == info.st_dev, item.inode == info.st_ino else { return nil }

        if kind == .cache {
            for sidecar in CleanupCandidate.databaseSidecars(url) {
                var pending = stat()
                guard lstat(sidecar.path, &pending) == -1, errno == ENOENT else { return nil }
            }
        }
        let firstFolder = relative.count > 1 && (location == .caches || location == .libraryLogs) ? relative.first : nil
        let bundle = firstFolder.flatMap { CleanupCandidate.validBundleID($0) ? $0 : nil }
        return Self(item: item, root: root, location: location, kind: kind, bundleID: bundle)
    }

    private static func classify(_ location: SharedStorageLocation, components: ArraySlice<String>, name: String,
                                 info: stat, now: Date) -> Kind? {
        switch location {
        case .caches:
            let excluded: Set<String> = ["com.apple.spotlight", "desktop pictures", "colorsync"]
            let packageExtensions: Set<String> = ["app", "bundle", "framework", "plugin", "pkg"]
            let disposable = !components.contains { component in
                let value = component.lowercased()
                return excluded.contains(value) || value.contains("aerial") || packageExtensions.contains((value as NSString).pathExtension)
            }
            let temporary = [".tmp", ".part", ".download", ".lock", "-shm", "-wal", "-journal"].contains { name.hasSuffix($0) }
            let lastWrite = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            guard disposable, !temporary, now.timeIntervalSince(lastWrite) >= 7 * 24 * 60 * 60 else { return nil }
            return .cache
        case .reports, .diagnostics:
            let reportSuffixes: Set<String> = ["ips", "crash", "hang", "spin", "diag", "dpsub", "panic"]
            return reportSuffixes.contains((name as NSString).pathExtension) ? .report : nil
        case .libraryLogs, .systemLogs, .printLogs:
            guard info.st_size > 10_000 else { return nil }
            if location == .printLogs {
                let pattern = #"^(access|error|page)_log\.[0-9]+(?:\.gz)?$"#
                return name.range(of: pattern, options: .regularExpression) == nil ? nil : .rotatedLog
            }
            return ClassifiedJunk.isRotatedLog(name) ? .rotatedLog : nil
        case .asl, .unifiedLog:
            return nil
        }
    }
}
