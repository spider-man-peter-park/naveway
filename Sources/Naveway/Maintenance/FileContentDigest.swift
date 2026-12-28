import CryptoKit
import Darwin
import Foundation

struct FileContentDigest: Hashable, Sendable {
    static let blockSize = 1024 * 1024
    let sha256: SHA256.Digest
    let resourceForkSHA256: SHA256.Digest?
    let resourceForkBytes: Int64

    // Foundation may keep each read buffer in the worker's autorelease pool until the scan ends.
    static func readBlock(from handle: FileHandle) throws -> Data? {
        try Task.checkCancellation()
        return try autoreleasepool { try handle.read(upToCount: blockSize) }
    }

    init(reading handle: FileHandle, progress: Progress? = nil) throws {
        try Task.checkCancellation()
        try handle.seek(toOffset: 0)
        var dataHash = SHA256()
        while let bytes = try Self.readBlock(from: handle), !bytes.isEmpty {
            dataHash.update(data: bytes)
            progress?.completedUnitCount += Int64(bytes.count)
        }
        sha256 = dataHash.finalize()

        let fork = try FileResourceFork(handle)
        resourceForkBytes = Int64(fork.size)
        guard fork.size > 0 else { resourceForkSHA256 = nil; return }
        var resourceHash = SHA256()
        for offset in fork.blockOffsets { resourceHash.update(data: try fork.readBlock(at: offset)) }
        resourceForkSHA256 = resourceHash.finalize()
    }
}

struct FileResourceFork {
    private static let name = "com.apple.ResourceFork"
    private let handle: FileHandle
    let size: Int

    init(_ handle: FileHandle) throws {
        self.handle = handle
        let count = fgetxattr(handle.fileDescriptor, Self.name, nil, 0, 0, 0)
        if count >= 0 { size = count }
        else if errno == ENOATTR || errno == ENOTSUP { size = 0 }
        else { throw Self.readFailure }
    }

    var blockOffsets: StrideTo<Int> { stride(from: 0, to: size, by: FileContentDigest.blockSize) }

    func readBlock(at offset: Int) throws -> Data {
        try Task.checkCancellation()
        guard let position = UInt32(exactly: offset) else { throw Self.readFailure }
        var block = Data(count: min(FileContentDigest.blockSize, size - offset))
        let read = block.withUnsafeMutableBytes { buffer in
            fgetxattr(handle.fileDescriptor, Self.name, buffer.baseAddress, buffer.count, position, 0)
        }
        guard read == block.count else { throw Self.readFailure }
        return block
    }

    private static var readFailure: CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
            "Naveway could not verify the file’s resource fork. Rescan before cleaning up."])
    }
}
