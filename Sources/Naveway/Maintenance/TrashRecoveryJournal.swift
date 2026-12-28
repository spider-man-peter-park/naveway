import Darwin
import Foundation
import os

struct TrashRecoveryJournal: Sendable {
    static let local = Self(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Naveway/Trash Recovery", isDirectory: true),
        requiresSystemTrash: true)

    private static let recordLimit = 64 * 1024
    let directory: URL
    let requiresSystemTrash: Bool
    private let sessionReceipts = OSAllocatedUnfairLock(initialState: [UUID: TrashRecovery.Receipt]())

    struct Snapshot: Sendable {
        var receipts: [TrashRecovery.Receipt] = []
        var unreadable = false
        var superseded = false
        var returned: Set<TrashRecovery.Receipt.ID> = []
    }

    func review(_ receipts: [TrashRecovery.Receipt]) -> Snapshot {
        var result = Snapshot()
        for receipt in receipts {
            var superseded = false
            if let pending = TrashRecovery.pendingReceipt(receipt, onSuperseded: { superseded = true }) {
                result.receipts.append(pending)
            } else if receipt.isAtOriginalLocation {
                // A missing entry in Trash alone does not establish that Finder put it back.
                result.returned.insert(receipt.id)
                forget(receipt.id)
            } else if superseded {
                result.superseded = true
                forget(receipt.id)
            }
        }
        return result
    }

    init(directory: URL, requiresSystemTrash: Bool) {
        self.directory = directory
        self.requiresSystemTrash = requiresSystemTrash
    }

    func prepare() throws {
        _ = try openDirectory(create: true)
    }

    func record(_ receipt: TrashRecovery.Receipt) throws {
        guard let folder = try openDirectory(create: false) else { throw CocoaError(.fileNoSuchFile) }
        let data = try JSONEncoder().encode(receipt)
        guard data.count <= Self.recordLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        let fd = folder.fileDescriptor
        let stage = ".\(UUID().uuidString).pending"
        let descriptor = openat(fd, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.systemError }
        defer { _ = unlinkat(fd, stage, 0) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard renameatx_np(fd, stage, fd, Self.name(receipt.id), UInt32(RENAME_EXCL)) == 0 else {
            throw Self.systemError
        }
    }

    func keepForSession(_ receipt: TrashRecovery.Receipt) {
        sessionReceipts.withLock { $0[receipt.id] = receipt }
    }

    func snapshot(including include: (TrashRecovery.Receipt) -> Bool = { _ in true }) -> Snapshot {
        var result = Snapshot(receipts: sessionReceipts.withLock { Array($0.values) })
        do {
            if let folder = try openDirectory(create: false) {
                for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
                    guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))),
                          name == Self.name(id) else { continue }
                    do { result.receipts.append(try read(id, in: folder)) }
                    catch let error as POSIXError where error.code == .ENOENT { continue }
                    catch { result.unreadable = true }
                }
            }
        } catch { result.unreadable = true }
        result.receipts = result.receipts.compactMap { receipt in
            // A library review must not probe or prune other categories in the journal.
            guard include(receipt) else { return nil }
            if let pending = TrashRecovery.pendingReceipt(receipt, onSuperseded: { result.superseded = true }) {
                return pending
            }
            forget(receipt.id)
            return nil
        }
        result.receipts.sort { ($0.movedAt, $0.id.uuidString) > ($1.movedAt, $1.id.uuidString) }
        return result
    }

    func forget(_ id: UUID) {
        _ = sessionReceipts.withLock { $0.removeValue(forKey: id) }
        if let folder = try? openDirectory(create: false) {
            _ = unlinkat(folder.fileDescriptor, Self.name(id), 0)
        }
    }

    private func openDirectory(create: Bool) throws -> FileHandle? {
        let parent = directory.deletingLastPathComponent()
        if create { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let base = open(parent.path, flags)
        guard base >= 0 else {
            if errno == ENOENT, !create { return nil }
            throw Self.systemError
        }
        defer { _ = close(base) }
        let name = directory.lastPathComponent
        if create, mkdirat(base, name, 0o700) != 0, errno != EEXIST { throw Self.systemError }
        let descriptor = openat(base, name, flags)
        guard descriptor >= 0 else {
            if errno == ENOENT, !create { return nil }
            throw Self.systemError
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw CocoaError(.fileReadNoPermission)
        }
        return handle
    }

    private func read(_ id: UUID, in folder: FileHandle) throws -> TrashRecovery.Receipt {
        let fd = openat(folder.fileDescriptor, Self.name(id), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Self.systemError }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size > 0, info.st_size <= Self.recordLimit,
              let data = try file.read(upToCount: Self.recordLimit + 1), data.count <= Self.recordLimit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let receipt = try JSONDecoder().decode(TrashRecovery.Receipt.self, from: data)
        guard receipt.id == id, receipt.original.isFileURL, receipt.trashed.isFileURL, !receipt.sessionOnly else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return receipt
    }

    private static func name(_ id: UUID) -> String {
        "\(id.uuidString).json"
    }

    private static var systemError: POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
