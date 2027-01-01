import CryptoKit
import Foundation

struct DuplicateGroup: Identifiable, Equatable, Sendable {
    let files: [InventoryItem]
    let digest: FileContentDigest?
    var resourceForkBytes: Int64 { digest?.resourceForkBytes ?? 0 }
    var id: URL { files[0].id }
    var bytesPerCopy: Int64 { files[0].bytes + resourceForkBytes }

    init(files: [InventoryItem], digest: FileContentDigest? = nil) {
        self.files = files
        self.digest = digest
    }
}

struct DuplicateReport: Sendable {
    let folders: ComparisonFolders
    var groups: [DuplicateGroup] = []
    var firstDeniedPath: URL?
    var skipped = 0
    var exclusions = FolderScanExclusions()

    static func scan(_ root: URL) throws -> Self {
        try scan(in: ComparisonFolders([root]))
    }

    static func scan(in folders: ComparisonFolders) throws -> Self {
        guard !folders.items.isEmpty else { throw ComparisonFolders.Failure.invalid }
        var result = Self(folders: folders)
        var candidates: [Int64: [InventoryItem]] = [:]
        for root in folders.items {
            try Task.checkCancellation()
            try folders.verifyRoot(root)
            guard let walk = FileManager.default.enumerator(at: root.url, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                    result.recordSkip(url, error)
                    return !Task.isCancelled
                }) else { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: root.url.path]) }
            for case let url as URL in walk {
                try Task.checkCancellation()
                do {
                    guard let info = try InventoryItem.attributes(at: url),
                          let item = InventoryItem(url: url, directory: false, info: info), item.bytes > 0 else { continue }
                    try folders.checks.check(url, under: root.url, info: info)
                    candidates[item.bytes, default: []].append(item)
                } catch let reason as FolderScanExclusions.Reason { result.exclusions.record(reason) }
                catch is CancellationError { throw CancellationError() }
                catch { result.recordSkip(url, error) }
            }
            try Task.checkCancellation()
            try folders.verifyRoot(root)
        }

        for items in candidates.values where items.count > 1 {
            var matches: [FileContentDigest: [InventoryItem]] = [:]
            var seenIdentities: Set<InventoryItem.Identity> = []
            for item in items.sorted(by: { $0.url.path < $1.url.path }) {
                try Task.checkCancellation()
                guard seenIdentities.insert(item.identity).inserted else { continue }
                do {
                    try folders.verify(item)
                    let hash = try fingerprint(item)
                    try folders.verify(item)
                    matches[hash, default: []].append(item)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result.recordSkip(item.url, error)
                }
            }
            for (digest, match) in matches {
                var groups: [[InventoryItem]] = []
                for item in match {
                    do {
                        if let index = try groups.firstIndex(where: { try sameContents($0[0], item, in: folders) }) {
                            groups[index].append(item)
                        } else {
                            groups.append([item])
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        result.recordSkip(item.url, error)
                    }
                }
                result.groups += groups.filter { $0.count > 1 }.map {
                    DuplicateGroup(files: $0, digest: digest)
                }
            }
        }
        try Task.checkCancellation()
        for root in folders.items { try folders.verifyRoot(root) }
        result.groups.sort { $0.id.path < $1.id.path }
        return result
    }

    private mutating func recordSkip(_ url: URL, _ error: Error) {
        skipped += 1
        if firstDeniedPath == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
            firstDeniedPath = url
        }
    }

    static func verifyPair(_ first: InventoryItem, _ second: InventoryItem, in root: URL) throws {
        try first.verify(in: root, directory: false, unchanged: true)
        try second.verify(in: root, directory: false, unchanged: true)
    }

    static func sameContents(_ first: InventoryItem, _ second: InventoryItem, in root: URL,
                             matching expected: FileContentDigest? = nil) throws -> Bool {
        try sameContents(first, second, in: ComparisonFolders([root]), matching: expected)
    }

    static func sameContents(_ first: InventoryItem, _ second: InventoryItem, in folders: ComparisonFolders,
                             matching expected: FileContentDigest? = nil) throws -> Bool {
        try Task.checkCancellation()
        try folders.verify(first)
        try folders.verify(second)
        guard first.identity != second.identity, first.bytes == second.bytes else { return false }
        let firstHandle = try first.openForReading()
        defer { try? firstHandle.close() }
        let secondHandle = try second.openForReading()
        defer { try? secondHandle.close() }
        let firstFork = try FileResourceFork(firstHandle)
        let secondFork = try FileResourceFork(secondHandle)
        guard firstFork.size == secondFork.size else { return false }
        // A pair can still be identical after a synchronized edit to both copies.
        if let expected, expected.resourceForkBytes != firstFork.size { return false }
        var resourceHash = expected?.resourceForkSHA256.map { _ in SHA256() }
        for offset in firstFork.blockOffsets {
            let block = try firstFork.readBlock(at: offset)
            guard try block == secondFork.readBlock(at: offset) else { return false }
            resourceHash?.update(data: block)
        }
        if let resourceHash, resourceHash.finalize() != expected?.resourceForkSHA256 { return false }
        var dataHash = expected.map { _ in SHA256() }
        while true {
            let block = try FileContentDigest.readBlock(from: firstHandle)
            guard block == (try FileContentDigest.readBlock(from: secondHandle)) else { return false }
            guard let block, !block.isEmpty else { break }
            dataHash?.update(data: block)
        }
        if let dataHash, dataHash.finalize() != expected?.sha256 { return false }
        try folders.verify(first)
        try folders.verify(second)
        return true
    }

    private static func fingerprint(_ item: InventoryItem) throws -> FileContentDigest {
        let handle = try item.openForReading()
        defer { try? handle.close() }
        return try FileContentDigest(reading: handle)
    }
}
