import CryptoKit
import Darwin
import Foundation

struct ReviewedDirectory: Sendable {
    struct FileSize: Sendable {
        let identity: InventoryItem.Identity
        let bytes: Int64
    }

    let item: InventoryItem
    let root: URL
    let fileSizes: [FileSize]
    let logicalBytes: Decimal
    let allocatedBytes: Decimal
    private struct Fingerprint: Equatable, Sendable {
        let root: String
        let descendants: Data
    }

    private let fingerprint: Fingerprint
    var descendantFingerprint: Data { fingerprint.descendants }
    private let allowsLinks: Bool
    private let validateName: (@Sendable (String) throws -> Void)?

    static func scan(_ url: URL, in root: URL, allowsLinks: Bool = true,
                     validateName: (@Sendable (String) throws -> Void)? = nil) throws -> Self? {
        guard let item = InventoryItem(url: url, directory: true),
              InventoryItem(url: root, directory: true)?.device == item.device else { return nil }
        let snapshot = try inspect(item, in: root, allowsLinks: allowsLinks, validateName: validateName, measure: true)
        return Self(item: item, root: root, fileSizes: snapshot.files, logicalBytes: snapshot.bytes,
                    allocatedBytes: snapshot.allocated, fingerprint: snapshot.fingerprint,
                    allowsLinks: allowsLinks, validateName: validateName)
    }

    func verifyReady() throws {
        let current = try Self.inspect(item, in: root, allowsLinks: allowsLinks, validateName: validateName, measure: false)
        guard current.fingerprint == fingerprint else { throw Self.changed() }
    }

    // Moving a folder to Trash changes its name and ctime, but not its children's relative paths.
    static func descendantFingerprint(at url: URL) throws -> Data {
        guard let item = InventoryItem(url: url, directory: true) else { throw changed() }
        return try inspect(item, in: url.deletingLastPathComponent(), allowsLinks: true,
                           validateName: nil, measure: false).fingerprint.descendants
    }

    private static func inspect(_ item: InventoryItem, in root: URL, allowsLinks: Bool,
                                validateName: (@Sendable (String) throws -> Void)?, measure: Bool) throws
        -> (fingerprint: Fingerprint, files: [FileSize], bytes: Decimal, allocated: Decimal) {
        try item.verify(in: root, directory: true, unchanged: true)
        let manager = FileManager.default
        var digest = SHA256()
        var files: [FileSize] = []
        var bytes = Decimal.zero
        var blocks = Decimal.zero
        var measured: Set<InventoryItem.Identity> = []
        var pending = [(item.url, "")]

        func state(_ attributes: stat) -> String {
            "\(attributes.st_mode):\(attributes.st_uid):\(attributes.st_ino):\(attributes.st_nlink):\(attributes.st_size)"
                + ":\(attributes.st_mtimespec.tv_sec):\(attributes.st_mtimespec.tv_nsec)"
                + ":\(attributes.st_ctimespec.tv_sec):\(attributes.st_ctimespec.tv_nsec)"
        }

        var rootAttributes = stat()
        guard lstat(item.url.path, &rootAttributes) == 0 else { throw changed() }
        if measure { blocks += Decimal(Int64(rootAttributes.st_blocks)) }

        while let (directory, prefix) = pending.popLast() {
            try Task.checkCancellation()
            guard InventoryItem.physicalSystemPath(directory.resolvingSymlinksInPath()).path ==
                    InventoryItem.physicalSystemPath(directory).path else { throw changed() }
            for name in try manager.contentsOfDirectory(atPath: directory.path).sorted() {
                try Task.checkCancellation()
                try validateName?(name)
                let url = directory.appendingPathComponent(name)
                guard let attributes = try InventoryItem.attributes(at: url),
                      attributes.st_dev == item.device else { throw changed() }
                // Include directory entries and link targets without opening any document or traversing a link.
                let type = attributes.st_mode & S_IFMT
                let relative = prefix + name
                digest.update(data: Data("\(relative)\0\(state(attributes))\0".utf8))
                switch type {
                case S_IFDIR:
                    if measure { blocks += Decimal(Int64(attributes.st_blocks)) }
                    pending.append((url, relative + "/"))
                case S_IFLNK where allowsLinks:
                    let destination = try manager.destinationOfSymbolicLink(atPath: url.path)
                    digest.update(data: Data("\(destination)\0".utf8))
                case S_IFREG:
                    if measure {
                        let identity = InventoryItem.Identity(device: attributes.st_dev, inode: attributes.st_ino)
                        if measured.insert(identity).inserted {
                            blocks += Decimal(Int64(attributes.st_blocks))
                            let size = Int64(attributes.st_size)
                            files.append(.init(identity: identity, bytes: size))
                            bytes += Decimal(size)
                        }
                    }
                default:
                    throw changed()
                }
            }
        }
        try item.verify(in: root, directory: true, unchanged: true)
        let fingerprint = Fingerprint(root: state(rootAttributes), descendants: Data(digest.finalize()))
        return (fingerprint, files, bytes, blocks * 512)
    }

    private static func changed() -> CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
            "The item or its location changed. Refresh the list before moving it to Trash."])
    }
}
