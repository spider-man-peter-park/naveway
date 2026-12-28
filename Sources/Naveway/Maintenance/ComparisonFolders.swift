import Foundation

struct ComparisonFolders: Sendable {
    private(set) var items: [InventoryItem] = []
    let checks = FolderFileChecks()
    private var rootsByPath: [[String]: InventoryItem] = [:]

    enum Failure: LocalizedError, Equatable {
        case invalid, overlap, changed
        var errorDescription: String? {
            switch self {
            case .invalid: "Choose folders on this Mac. Files, packages and symbolic links are not supported."
            case .overlap: "Choose either a folder or its subfolder. The current list is unchanged."
            case .changed: "A selected folder changed or moved. Remove it and select it again."
            }
        }
    }

    init() {}

    init(scannedFolder: InventoryItem) {
        items = [scannedFolder]
        rootsByPath[InventoryItem.physicalSystemPath(scannedFolder.url).pathComponents] = scannedFolder
    }

    init(_ urls: [URL]) throws {
        try add(urls)
    }

    mutating func add(_ urls: [URL]) throws {
        // Validate the entire drop before replacing the reviewed list.
        try Task.checkCancellation()
        guard !urls.isEmpty else { return }
        // A renamed selection has the same identity at its new path. Check the old
        // path before deduplicating so a drop cannot silently keep an invalid root.
        for folder in items {
            try Task.checkCancellation()
            try verifyRoot(folder)
        }
        var proposed = self
        var identities = Set(items.map(\.identity))
        for url in urls {
            try Task.checkCancellation()
            guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
                  !url.pathComponents.contains("..") else { throw Failure.invalid }
            let path = InventoryItem.physicalSystemPath(url)
            guard let folder = try InventoryItem(checking: path, directory: true),
                  InventoryItem.physicalSystemPath(path.resolvingSymlinksInPath()).path == path.path,
                  try path.resourceValues(forKeys: [.isPackageKey]).isPackage != true else { throw Failure.invalid }
            guard identities.insert(folder.identity).inserted else { continue }
            let components = path.pathComponents
            guard proposed.rootsByPath[components] == nil else { throw Failure.changed }
            proposed.rootsByPath[components] = folder
            proposed.items.append(folder)
        }
        // Check ancestors after indexing the whole drop so either order catches nested roots.
        for path in proposed.rootsByPath.keys {
            try Task.checkCancellation()
            guard proposed.ancestor(of: path) == nil else { throw Failure.overlap }
        }
        self = proposed
    }

    mutating func remove(_ folder: InventoryItem) {
        guard let index = items.firstIndex(where: { $0.id == folder.id }) else { return }
        let removed = items.remove(at: index)
        rootsByPath.removeValue(forKey: InventoryItem.physicalSystemPath(removed.url).pathComponents)
    }

    func verifyRoot(_ folder: InventoryItem) throws {
        do {
            _ = try folder.finderSelectionURL()
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw error
        } catch {
            throw Failure.changed
        }
    }

    func previewURL(_ item: InventoryItem) throws -> URL {
        try verifyForReview(item)
        return item.url
    }

    func verifyForReview(_ item: InventoryItem) throws {
        try verify(item, checkWrites: true)
        try item.verifyReadable()
    }

    func containing(_ item: InventoryItem) -> InventoryItem? {
        ancestor(of: InventoryItem.physicalSystemPath(item.url).pathComponents)
    }

    private func ancestor(of components: [String]) -> InventoryItem? {
        var path = components
        while !path.isEmpty {
            path.removeLast()
            if let root = rootsByPath[path] { return root }
        }
        return nil
    }

    func verify(_ item: InventoryItem, checkWrites: Bool = false) throws {
        guard let root = containing(item) else { throw Failure.changed }
        try verifyRoot(root)
        try item.verify(in: root.url, directory: false, unchanged: true)
        guard let info = try InventoryItem.attributes(at: item.url), item.matchesVersion(of: info) else {
            throw TrashRecovery.Failure.reviewedItemChanged
        }
        try checks.check(item.url, under: root.url, info: info)
        if checkWrites { try item.verifyWriteVersion(against: info) }
    }
}
