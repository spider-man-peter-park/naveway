import Darwin
import Foundation

enum TrashRecovery {
    static let didRestore = Notification.Name("Naveway.TrashRecovery.didRestore")

    struct Receipt: Codable, Identifiable, Sendable {
        let id: UUID
        let movedAt: Date
        let original: URL
        let trashed: URL
        var sessionOnly: Bool
        fileprivate let originalFolder: FolderState
        fileprivate let trashFolder: FolderState
        fileprivate let state: FileState
        fileprivate let entryStamp: EntryStamp?
        fileprivate let writeVersion: FileWriteVersion?
        fileprivate let descendantFingerprint: Data?
        // The native Trash is on the original volume. Recheck its naming rules when reopening a record.
        fileprivate var caseSensitiveNames = false

        private enum CodingKeys: String, CodingKey {
            case id, movedAt, original, trashed, sessionOnly, originalFolder, trashFolder, state, entryStamp, writeVersion, descendantFingerprint
        }

        var fileBytes: Int64? { state.identity.type == S_IFREG ? state.bytes : nil }

        var isAtOriginalLocation: Bool {
            guard original.isFileURL, let parent = OpenFolder(original.deletingLastPathComponent()),
                  originalFolder.matches(parent.folder) else { return false }
            return state.identity.matches(parent.state(of: original.lastPathComponent)?.identity)
        }

        fileprivate func restorePath(caseSensitive: Bool) -> String {
            let path = URL(fileURLWithPath: originalFolder.path, isDirectory: true)
                .appendingPathComponent(original.lastPathComponent, isDirectory: false).path
            return caseSensitive ? path : path.folding(options: .caseInsensitive, locale: nil)
        }
    }

    struct RestoreSelection {
        let visible: [Receipt]
        let batch: [Receipt]
        let conflicts: Set<Receipt.ID>

        init(_ receipts: [Receipt], selected: Set<Receipt.ID>, query: String = "") {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            visible = term.isEmpty ? receipts : receipts.filter {
                $0.original.path.localizedStandardContains(term) || $0.trashed.lastPathComponent.localizedStandardContains(term)
            }
            batch = visible.filter { selected.contains($0.id) }
            let sensitive = Set(batch.compactMap { $0.caseSensitiveNames ? $0.originalFolder.identity.device : nil })
            let destinations = Dictionary(grouping: batch) {
                $0.restorePath(caseSensitive: sensitive.contains($0.originalFolder.identity.device))
            }
            conflicts = Set(destinations.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
        }

        var canRestore: Bool { !batch.isEmpty && conflicts.isEmpty }
    }

    struct Outcome: Sendable {
        var restored: Set<Receipt.ID> = []
        var failures: [Receipt.ID: String] = [:]
    }

    fileprivate struct FileIdentity: Codable, Sendable {
        let device: dev_t
        let inode: ino_t
        let type: mode_t
        let birthSeconds: Int
        let birthNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            type = info.st_mode & S_IFMT
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }

        func matches(_ current: Self?) -> Bool {
            guard let current, device == current.device, inode == current.inode, type == current.type else { return false }
            if type == S_IFDIR {
                return DirectoryCreationTime.matches(
                    timespec(tv_sec: birthSeconds, tv_nsec: birthNanoseconds),
                    timespec(tv_sec: current.birthSeconds, tv_nsec: current.birthNanoseconds))
            }
            return birthSeconds == current.birthSeconds && birthNanoseconds == current.birthNanoseconds
        }
    }

    fileprivate struct FileState: Codable, Sendable {
        let identity: FileIdentity
        let bytes: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init(_ info: stat) {
            identity = FileIdentity(info)
            bytes = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }

        func matchesVersion(of item: InventoryItem) -> Bool {
            identity.device == item.device && identity.inode == item.inode &&
                identity.type == (item.isDirectory ? S_IFDIR : S_IFREG) && bytes == item.bytes &&
                modifiedSeconds == item.modifiedSeconds && modifiedNanoseconds == item.modifiedNanoseconds
        }

        func matches(_ current: Self?) -> Bool {
            guard let current else { return false }
            return identity.matches(current.identity) && bytes == current.bytes &&
                modifiedSeconds == current.modifiedSeconds && modifiedNanoseconds == current.modifiedNanoseconds
        }
    }

    fileprivate struct FolderState: Codable, Sendable {
        let path: String
        let identity: FileIdentity

        func matches(_ current: Self?) -> Bool {
            guard let current else { return false }
            return path == current.path && identity.type == S_IFDIR && identity.matches(current.identity)
        }
    }

    // A file can leave Trash and return under the same name without changing its inode or contents.
    fileprivate struct EntryStamp: Codable, Equatable, Sendable {
        let added: Bool
        let seconds: Int
        let nanoseconds: Int

        init(_ time: timespec, added: Bool) {
            self.added = added
            seconds = time.tv_sec
            nanoseconds = time.tv_nsec
        }

        var date: Date {
            Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000)
        }
    }

    private enum EntryStatus {
        case current, missing, superseded, unavailable
    }

    private struct OpenFolder {
        let handle: FileHandle
        let folder: FolderState
        var descriptor: Int32 { handle.fileDescriptor }
        var caseSensitiveNames: Bool { fpathconf(descriptor, _PC_CASE_SENSITIVE) > 0 }

        init?(_ url: URL) {
            guard let canonical = realpath(url.path, nil) else { return nil }
            defer { free(canonical) }
            // Search access is sufficient for an item whose path macOS already returned.
            let descriptor = Darwin.open(canonical, O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { return nil }
            self.handle = handle
            folder = FolderState(path: String(cString: canonical), identity: FileIdentity(info))
        }

        // Darwin returns the mask, file ID and date added together, relative to the verified folder.
        private struct EntryAttributes {
            var length: UInt32 = 0
            var returned = attribute_set_t()
            var fileID: UInt64 = 0
            var added = timespec()
        }

        func stamp(_ name: String, info: stat) -> EntryStamp {
            var request = attrlist()
            request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            request.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_FILEID | ATTR_CMN_ADDEDTIME)
            var reply = EntryAttributes()
            guard getattrlistat(descriptor, name, &request, &reply, MemoryLayout<EntryAttributes>.size, UInt(FSOPT_NOFOLLOW)) == 0,
                  reply.length == MemoryLayout<EntryAttributes>.size, reply.returned.commonattr == request.commonattr,
                  reply.fileID == info.st_ino, reply.added.tv_sec > 0 else {
                // A volume without per-directory timestamps must also pass a metadata change check.
                return EntryStamp(info.st_ctimespec, added: false)
            }
            return EntryStamp(reply.added, added: true)
        }

        func status(of receipt: Receipt) -> EntryStatus {
            let name = receipt.trashed.lastPathComponent
            guard TrashRecovery.isValidName(name) else { return .unavailable }
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                return errno == ENOENT ? .missing : .unavailable
            }
            let current = FileState(info)
            guard receipt.state.identity.matches(current.identity) else { return .superseded }
            if let expected = receipt.entryStamp {
                if expected.added {
                    let actual = stamp(name, info: info)
                    guard actual.added else { return .unavailable }
                    guard actual == expected else { return .superseded }
                } else if expected != EntryStamp(info.st_ctimespec, added: false) {
                    return .unavailable
                }
            } else {
                // Legacy records predate the stamp. A later directory entry cannot be the recorded move.
                let actual = stamp(name, info: info)
                if actual.date > receipt.movedAt { return actual.added ? .superseded : .unavailable }
            }
            if let expected = receipt.writeVersion,
               FileWriteVersion(name, relativeTo: descriptor, info: info) != expected { return .unavailable }
            return receipt.state.matches(current) ? .current : .unavailable
        }

        func state(of name: String, matching version: FileWriteVersion? = nil) -> FileState? {
            guard TrashRecovery.isValidName(name) else { return nil }
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            if let version, FileWriteVersion(name, relativeTo: descriptor, info: info) != version { return nil }
            let state = FileState(info)
            return state.identity.type == S_IFREG || state.identity.type == S_IFDIR ? state : nil
        }
    }

    enum Failure: LocalizedError {
        case reviewedItemChanged, originalFolderChanged, trashItemChanged, originalOccupied, recoveryRecordUnavailable

        var errorDescription: String? {
            switch self {
            case .reviewedItemChanged: "The item or its location changed. Refresh the list before moving it to Trash."
            case .originalFolderChanged: "The original folder changed or is unavailable. Review this item in Finder."
            case .trashItemChanged: "The item in Trash changed or is unavailable. Review it in Finder."
            case .originalOccupied: "An item already exists at the original path. Review both items in Finder."
            case .recoveryRecordUnavailable: "Naveway could not save a recovery record. The item remains at its original path."
            }
        }
    }

    static func move(_ url: URL, journal: TrashRecoveryJournal? = nil, reviewed: InventoryItem? = nil,
                     directory: ReviewedDirectory? = nil, using move: ((URL) throws -> URL?)? = nil) throws -> Receipt? {
        do { try journal?.prepare() }
        catch { throw Failure.recoveryRecordUnavailable }
        let original = url.standardizedFileURL
        guard original.isFileURL, let parent = OpenFolder(original.deletingLastPathComponent()),
              let state = parent.state(of: original.lastPathComponent, matching: reviewed?.writeVersion) else {
            throw Failure.reviewedItemChanged
        }
        if let reviewed {
            let physical = URL(fileURLWithPath: parent.folder.path, isDirectory: true)
                .appendingPathComponent(original.lastPathComponent)
            guard InventoryItem.physicalSystemPath(reviewed.url).path == physical.path,
                  state.matchesVersion(of: reviewed) else { throw Failure.reviewedItemChanged }
        }
        let descendants: Data?
        if let directory {
            guard InventoryItem.physicalSystemPath(directory.item.url).path == InventoryItem.physicalSystemPath(original).path,
                  state.matchesVersion(of: directory.item) else { throw Failure.reviewedItemChanged }
            descendants = directory.descendantFingerprint
        } else if state.identity.type == S_IFDIR {
            // Some reviews use a specialized inventory rather than ReviewedDirectory.
            descendants = try ReviewedDirectory.descendantFingerprint(at: original)
            guard state.matches(parent.state(of: original.lastPathComponent)) else { throw Failure.reviewedItemChanged }
        } else {
            descendants = nil
        }
        let destination = try (move ?? moveToSystemTrash)(url)
        guard let destination, destination.isFileURL else { return nil }
        let trashed = destination.standardizedFileURL
        let name = trashed.lastPathComponent
        var info = stat()
        guard trashed != original, isValidName(name), let trash = OpenFolder(trashed.deletingLastPathComponent()),
              fstatat(trash.descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0, state.matches(FileState(info)) else { return nil }
        // Record the post-move change time on volumes without write generations.
        let version = state.identity.type == S_IFREG ? FileWriteVersion(name, relativeTo: trash.descriptor, info: info) : nil
        var receipt = Receipt(id: UUID(), movedAt: Date(), original: original, trashed: trashed,
                              sessionOnly: false, originalFolder: parent.folder, trashFolder: trash.folder,
                              state: state, entryStamp: trash.stamp(name, info: info), writeVersion: version,
                              descendantFingerprint: descendants, caseSensitiveNames: parent.caseSensitiveNames)
        if let journal {
            do { try journal.record(receipt) }
            catch {
                do { try restore(receipt) }
                catch {
                    receipt.sessionOnly = true
                    journal.keepForSession(receipt)
                    return receipt
                }
                throw Failure.recoveryRecordUnavailable
            }
        }
        return receipt
    }

    private static func moveToSystemTrash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    static func restore(_ receipt: Receipt) throws {
        guard receipt.original.isFileURL, isValidName(receipt.original.lastPathComponent),
              let target = OpenFolder(receipt.original.deletingLastPathComponent()),
              receipt.originalFolder.matches(target.folder) else { throw Failure.originalFolderChanged }
        let source = try verifiedTrashFolder(receipt)
        // Legacy records have no tree fingerprint. Never establish one from an unreviewed Trash item.
        if let expected = receipt.descendantFingerprint {
            guard receipt.state.identity.type == S_IFDIR,
                  (try? ReviewedDirectory.descendantFingerprint(at: receipt.trashed)) == expected else {
                throw Failure.trashItemChanged
            }
            // A long inspection can outlive either directory. Recheck both names before the exclusive rename.
            guard target.folder.matches(OpenFolder(receipt.original.deletingLastPathComponent())?.folder) else {
                throw Failure.originalFolderChanged
            }
            _ = try verifiedTrashFolder(receipt)
        }

        guard renameatx_np(source.descriptor, receipt.trashed.lastPathComponent,
                           target.descriptor, receipt.original.lastPathComponent,
                           UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
            let code = errno
            if code == EEXIST || code == ENOTEMPTY { throw Failure.originalOccupied }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    static func restore(_ receipts: [Receipt], journal: TrashRecoveryJournal? = nil) -> Outcome {
        var outcome = Outcome()
        // Scoped reviews can list a removed child before its parent. Restore only selected ancestors,
        // from the shallowest folder down, and still verify each original directory by identity.
        let ordered = receipts.map { (receipt: $0, depth: ($0.originalFolder.path as NSString).pathComponents.count) }
            .sorted { $0.depth < $1.depth }
        for (receipt, _) in ordered {
            do {
                if journal?.requiresSystemTrash == true, !isInSystemTrash(receipt) {
                    throw Failure.trashItemChanged
                }
                try restore(receipt)
                outcome.restored.insert(receipt.id)
                journal?.forget(receipt.id)
            } catch { outcome.failures[receipt.id] = error.localizedDescription }
        }
        if !outcome.restored.isEmpty {
            let paths = receipts.filter { outcome.restored.contains($0.id) }.map(\.original)
            NotificationCenter.default.post(name: didRestore, object: paths)
        }
        return outcome
    }

    static func withPreviewFile<Result>(_ receipt: Receipt, journal: TrashRecoveryJournal,
                                        read: (FileHandle) throws -> Result) throws -> Result {
        guard receipt.fileBytes != nil, !journal.requiresSystemTrash || isInSystemTrash(receipt) else {
            throw Failure.trashItemChanged
        }
        let folder = try verifiedTrashFolder(receipt)
        let name = receipt.trashed.lastPathComponent
        let descriptor = openat(folder.descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.trashItemChanged }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        func verify() throws {
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_nlink == 1, receipt.state.matches(FileState(info)) else {
                throw Failure.trashItemChanged
            }
        }
        try verify()
        let result = try read(file)
        try verify()
        _ = try verifiedTrashFolder(receipt)
        return result
    }

    private static func verifiedTrashFolder(_ receipt: Receipt) throws -> OpenFolder {
        guard receipt.trashed.isFileURL, let source = OpenFolder(receipt.trashed.deletingLastPathComponent()),
              receipt.trashFolder.matches(source.folder), source.status(of: receipt) == .current else {
            throw Failure.trashItemChanged
        }
        return source
    }

    static func locationInTrash(_ receipt: Receipt) throws -> URL {
        guard isInSystemTrash(receipt) else { throw Failure.trashItemChanged }
        _ = try verifiedTrashFolder(receipt)
        return receipt.trashed
    }

    static func pendingReceipt(_ receipt: Receipt, onSuperseded: () -> Void = {}) -> Receipt? {
        let name = receipt.trashed.lastPathComponent
        guard receipt.trashed.isFileURL, isValidName(name),
              let source = OpenFolder(receipt.trashed.deletingLastPathComponent()),
              receipt.trashFolder.matches(source.folder) else { return receipt }
        switch source.status(of: receipt) {
        case .missing: return nil
        case .superseded:
            onSuperseded()
            return nil
        case .current, .unavailable: break
        }
        var pending = receipt
        if source.folder.identity.device == receipt.originalFolder.identity.device {
            pending.caseSensitiveNames = source.caseSensitiveNames
        }
        return pending
    }

    private static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    private static func isInSystemTrash(_ receipt: Receipt) -> Bool {
        let parent = receipt.trashed.deletingLastPathComponent()
        guard parent.isFileURL, let trash = try? FileManager.default.url(for: .trashDirectory,
            in: .userDomainMask, appropriateFor: parent, create: false) else { return false }
        return trash.resolvingSymlinksInPath().path == parent.resolvingSymlinksInPath().path
    }
}
