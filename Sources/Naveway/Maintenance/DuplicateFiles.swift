import CryptoKit
import Foundation

struct DuplicateGroup: Identifiable, Sendable {
    let files: [InventoryItem]
    var id: URL { files[0].id }
}

struct DuplicateReport: Sendable {
    var groups: [DuplicateGroup] = []
    var skipped = 0

    static func scan(_ root: URL) throws -> Self {
        var result = Self()
        var candidates: [Int64: [InventoryItem]] = [:]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                result.skipped += 1
                return true
            }) else { throw CocoaError(.fileReadNoPermission) }
        for case let url as URL in walk {
            try Task.checkCancellation()
            if let item = InventoryItem(url: url), item.bytes > 0 {
                candidates[item.bytes, default: []].append(item)
            }
        }

        for items in candidates.values where items.count > 1 {
            var matches: [SHA256.Digest: [InventoryItem]] = [:]
            for item in items.sorted(by: { $0.url.path < $1.url.path }) {
                try Task.checkCancellation()
                do {
                    try item.verify(in: root, directory: false)
                    let hash = try fingerprint(item)
                    matches[hash, default: []].append(item)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result.skipped += 1
                }
            }
            for match in matches.values {
                var groups: [[InventoryItem]] = []
                for item in match {
                    if let index = groups.firstIndex(where: { sameContents($0[0], item) }) {
                        groups[index].append(item)
                    } else {
                        groups.append([item])
                    }
                }
                result.groups += groups.filter { group in
                    group.contains { $0.device != group[0].device || $0.inode != group[0].inode }
                }.map { DuplicateGroup(files: $0) }
            }
        }
        result.groups.sort { $0.id.path < $1.id.path }
        return result
    }

    static func sameContents(_ first: InventoryItem, _ second: InventoryItem) -> Bool {
        FileManager.default.contentsEqual(atPath: first.url.path, andPath: second.url.path)
    }

    private static func fingerprint(_ item: InventoryItem) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: item.url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize()
    }
}
