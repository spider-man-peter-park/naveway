import Darwin
import Foundation

enum DiskMapKind: Sendable {
    case folder, file, package, otherHardLink
}

struct DiskMapNode: Identifiable, Sendable {
    let id: Int
    let parent: Int?
    let name: String
    let kind: DiskMapKind
    var allocated: Int64 = 0
    var logical: Int64 = 0
    var fileCount = 0
    var children: [Int] = []
}

struct DiskScanProgress: Sendable {
    var entries = 0
    var files = 0
    var allocated: Int64 = 0
    var unreadable = 0
    var symlinks = 0
    var hardLinks = 0
    var mountedFolders = 0
    var repeatedFolders = 0
    var specialFiles = 0
}

struct DiskMapReport: Sendable {
    let root: URL
    let nodes: [DiskMapNode]
    let progress: DiskScanProgress
    let readErrors: [String]

    func url(for id: Int) -> URL {
        var components: [String] = []
        var index = id
        while let parent = nodes[index].parent {
            components.append(nodes[index].name)
            index = parent
        }
        return components.reversed().reduce(root) { $0.appendingPathComponent($1) }
    }
}

enum DiskMapScanner {
    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    private struct Folder {
        let node: Int
        let insidePackage: Bool
    }

    static func scan(_ root: URL, includeMountedVolumes: Bool = false,
        progress: @Sendable (DiskScanProgress) -> Void = { _ in }) throws -> DiskMapReport {
        try Task.checkCancellation()
        let components = root.pathComponents
        guard root.isFileURL, components.first == "/" else { throw CocoaError(.fileReadInvalidFileName) }
        var path = URL(fileURLWithPath: "/", isDirectory: true)
        var rootInfo = stat()
        for name in components.dropFirst() {
            guard name != ".", name != ".." else { throw CocoaError(.fileReadInvalidFileName) }
            path.appendPathComponent(name)
            guard lstat(path.path, &rootInfo) == 0 else { throw posix(path.path) }
            guard rootInfo.st_mode & S_IFMT == S_IFDIR else {
                throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey: "Choose a physical folder or volume. Symbolic links are skipped."])
            }
        }
        guard lstat(root.path, &rootInfo) == 0 else { throw posix(root.path) }
        var nodes = [DiskMapNode(id: 0, parent: nil, name: root.lastPathComponent.isEmpty ? "/" : root.lastPathComponent, kind: .folder)]
        var stats = DiskScanProgress()
        var errors: [String] = []
        var folders: [Int: Folder] = [:]
        var seenDirectories: Set<Identity> = []
        var seenLinks: Set<Identity> = []
        var nextUpdate = ContinuousClock.now

        func add(_ name: String, parent: Int, kind: DiskMapKind) -> Int {
            let index = nodes.count
            nodes.append(DiskMapNode(id: index, parent: parent, name: name, kind: kind))
            nodes[parent].children.append(index)
            return index
        }
        func recordError(_ path: String, _ code: Int32) {
            stats.unreadable += 1
            if errors.count < 25 { errors.append("\(path) — \(posix(path, code: code).localizedDescription)") }
        }

        guard let input = strdup(root.path) else { throw posix(root.path) }
        defer { free(input) }
        let flags = FTS_PHYSICAL | FTS_NOCHDIR | (includeMountedVolumes ? 0 : FTS_XDEV)
        try [input, nil].withUnsafeBufferPointer { paths in
            guard let walk = fts_open(paths.baseAddress, flags, nil) else { throw posix(root.path) }
            defer { _ = fts_close(walk) }
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = fts_read(walk) else {
                    if errno != 0 { throw posix(root.path) }
                    break
                }
                let level = Int(entry.pointee.fts_level)
                let info = Int32(entry.pointee.fts_info)
                if info == FTS_DP { continue }
                stats.entries += 1
                if stats.entries == 1 || (stats.entries.isMultiple(of: 64) && ContinuousClock.now >= nextUpdate) {
                    progress(stats)
                    nextUpdate = .now.advanced(by: .milliseconds(240))
                }
                let fullPath = String(cString: entry.pointee.fts_path)
                switch info {
                case FTS_DNR, FTS_ERR, FTS_NS:
                    recordError(fullPath, entry.pointee.fts_errno)
                case FTS_DC:
                    stats.repeatedFolders += 1
                case FTS_SL, FTS_SLNONE:
                    stats.symlinks += 1
                case FTS_D:
                    guard let directory = entry.pointee.fts_statp?.pointee else { continue }
                    if !includeMountedVolumes && directory.st_dev != rootInfo.st_dev {
                        stats.mountedFolders += 1
                        _ = fts_set(walk, entry, FTS_SKIP)
                        continue
                    }
                    guard seenDirectories.insert(Identity(directory)).inserted else {
                        stats.repeatedFolders += 1
                        _ = fts_set(walk, entry, FTS_SKIP)
                        continue
                    }
                    if level == 0 {
                        folders[0] = Folder(node: 0, insidePackage: false)
                    } else if let parent = folders[level - 1] {
                        if parent.insidePackage { folders[level] = parent; continue }
                        let url = URL(fileURLWithPath: fullPath, isDirectory: true)
                        let package = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
                        let id = add(url.lastPathComponent, parent: parent.node, kind: package ? .package : .folder)
                        folders[level] = Folder(node: id, insidePackage: package)
                    }
                case FTS_F:
                    guard let parent = folders[level - 1], let file = entry.pointee.fts_statp?.pointee else { continue }
                    let repeated = file.st_nlink > 1 && !seenLinks.insert(Identity(file)).inserted
                    let index = parent.insidePackage ? parent.node : add((fullPath as NSString).lastPathComponent,
                        parent: parent.node, kind: repeated ? .otherHardLink : .file)
                    if repeated { stats.hardLinks += 1; continue }
                    let blocks = max(0, Int64(file.st_blocks)) * 512
                    nodes[index].allocated += blocks
                    nodes[index].logical += max(0, file.st_size)
                    nodes[index].fileCount += 1
                    stats.files += 1
                    stats.allocated += blocks
                default:
                    stats.specialFiles += 1
                }
            }
        }

        for index in nodes.indices.reversed() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            if let parent = nodes[index].parent {
                let child = nodes[index]
                nodes[parent].allocated += child.allocated
                nodes[parent].logical += child.logical
                nodes[parent].fileCount += child.fileCount
            }
        }
        // Sorting a parent's stored indexes allows navigation without rescanning the disk.
        for index in nodes.indices where nodes[index].children.count > 1 {
            try Task.checkCancellation()
            let sorted = nodes[index].children.sorted {
                let lhs = nodes[$0], rhs = nodes[$1]
                return lhs.allocated == rhs.allocated ? lhs.name < rhs.name : lhs.allocated > rhs.allocated
            }
            nodes[index].children = sorted
        }
        progress(stats)
        return DiskMapReport(root: root, nodes: nodes, progress: stats, readErrors: errors)
    }

    private static func posix(_ path: String, code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }
}
