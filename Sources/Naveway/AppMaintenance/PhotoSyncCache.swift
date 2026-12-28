import Foundation

struct PhotoSyncCache: Sendable {
    let folder: InventoryItem
    let files: [InventoryItem]
    let logicalBytes: Decimal
    private let buckets: [InventoryItem]

    static func scan(home: URL) throws -> Self? {
        let pictures = home.appendingPathComponent("Pictures", isDirectory: true).standardizedFileURL
        return try inspect(pictures.appendingPathComponent("iPod Photo Cache", isDirectory: true))
    }

    func verifyReady() throws {
        guard let current = try Self.inspect(folder.url),
              Self.sameSnapshot(folder, current.folder),
              files.count == current.files.count,
              buckets.count == current.buckets.count,
              zip(files, current.files).allSatisfy({ Self.sameSnapshot($0, $1) }),
              zip(buckets, current.buckets).allSatisfy({ Self.sameSnapshot($0, $1) }) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "The item or its location changed. Refresh the list before moving it to Trash."])
        }
    }

    private static func inspect(_ root: URL) throws -> Self? {
        guard root.resolvingSymlinksInPath().standardizedFileURL.path == root.path,
              let folder = InventoryItem(url: root, directory: true) else { return nil }

        var files: [InventoryItem] = []
        var buckets: [InventoryItem] = []
        var database: InventoryItem?
        var hasThumbnails = false
        for name in try names(in: root) {
            try Task.checkCancellation()
            let url = root.appendingPathComponent(name)
            if isBucket(name) {
                guard let bucket = InventoryItem(url: url, directory: true),
                      bucket.device == folder.device else { return nil }
                for child in try names(in: url) {
                    try Task.checkCancellation()
                    guard let file = thumbnailOrFinderMetadata(url.appendingPathComponent(child)),
                          file.device == folder.device else { return nil }
                    files.append(file)
                    hasThumbnails = hasThumbnails || child != ".DS_Store"
                }
                try bucket.verify(in: root, directory: true, unchanged: true)
                buckets.append(bucket)
            } else if name.caseInsensitiveCompare("Photo Database") == .orderedSame {
                guard database == nil,
                      let file = InventoryItem(url: url, requiresSingleLink: true),
                      file.device == folder.device else { return nil }
                database = file
                files.append(file)
            } else {
                guard let file = thumbnailOrFinderMetadata(url), file.device == folder.device else { return nil }
                files.append(file)
                hasThumbnails = hasThumbnails || name != ".DS_Store"
            }
        }
        guard let database, hasThumbnails else { return nil }
        try database.verify(in: root, directory: false, unchanged: true, requiresSingleLink: true)
        let input = try database.openForReading()
        defer { try? input.close() }
        let header = try input.read(upToCount: 4)
        guard header == Data("mhfd".utf8) || header == Data("dfhm".utf8) else { return nil }
        try folder.verify(in: root.deletingLastPathComponent(), directory: true, unchanged: true)
        // Each file above was verified to have only one link.
        let bytes = files.reduce(Decimal.zero) { $0 + Decimal($1.bytes) }
        return Self(folder: folder, files: files, logicalBytes: bytes, buckets: buckets)
    }

    private static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private static func isBucket(_ name: String) -> Bool {
        let bytes = name.utf8
        return bytes.count == 3 && (bytes.first == 70 || bytes.first == 102)
            && bytes.dropFirst().allSatisfy { (48...57).contains($0) }
    }

    private static func thumbnailOrFinderMetadata(_ url: URL) -> InventoryItem? {
        guard url.lastPathComponent == ".DS_Store" || url.pathExtension.lowercased() == "ithmb" else { return nil }
        return InventoryItem(url: url, requiresSingleLink: true)
    }

    private static func sameSnapshot(_ original: InventoryItem, _ current: InventoryItem) -> Bool {
        original.url == current.url && original.identity == current.identity && original.bytes == current.bytes
            && original.modifiedSeconds == current.modifiedSeconds
            && original.modifiedNanoseconds == current.modifiedNanoseconds
    }
}
