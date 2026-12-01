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
            var seenIdentities: Set<InventoryItem.Identity> = []
            for item in items.sorted(by: { $0.url.path < $1.url.path }) {
                try Task.checkCancellation()
                guard seenIdentities.insert(item.identity).inserted else { continue }
                do {
                    try item.verify(in: root, directory: false, unchanged: true)
                    let hash = try fingerprint(item)
                    try item.verify(in: root, directory: false, unchanged: true)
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
                    do {
                        if let index = try groups.firstIndex(where: { try sameContents($0[0], item, in: root) }) {
                            groups[index].append(item)
                        } else {
                            groups.append([item])
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        result.skipped += 1
                    }
                }
                result.groups += groups.filter { $0.count > 1 }.map { DuplicateGroup(files: $0) }
            }
        }
        result.groups.sort { $0.id.path < $1.id.path }
        return result
    }

    static func verifyPair(_ first: InventoryItem, _ second: InventoryItem, in root: URL) throws {
        try first.verify(in: root, directory: false, unchanged: true)
        try second.verify(in: root, directory: false, unchanged: true)
    }

    static func sameContents(_ first: InventoryItem, _ second: InventoryItem, in root: URL) throws -> Bool {
        try Task.checkCancellation()
        try verifyPair(first, second, in: root)
        guard first.identity != second.identity, first.bytes == second.bytes else { return false }
        let firstHandle = try FileHandle(forReadingFrom: first.url)
        defer { try? firstHandle.close() }
        let secondHandle = try FileHandle(forReadingFrom: second.url)
        defer { try? secondHandle.close() }
        while true {
            try Task.checkCancellation()
            let block = try firstHandle.read(upToCount: 1024 * 1024)
            guard block == (try secondHandle.read(upToCount: 1024 * 1024)) else { return false }
            if block?.isEmpty != false { break }
        }
        try verifyPair(first, second, in: root)
        return true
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
