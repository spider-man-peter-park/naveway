import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

struct MediaFileStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let bytes: Int64
    let modified: timespec

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modified = info.st_mtimespec
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.bytes == rhs.bytes
            && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
    }
}

enum ChatMediaFolderAge: String, CaseIterable, Identifiable {
    case all = "Any time", old = "Over 90 days ago", recent = "Last 90 days"
    var id: Self { self }

    func includes(_ created: Date?, asOf date: Date) -> Bool {
        guard self != .all else { return true }
        guard let created, created <= date else { return false }
        let isOlder = date.timeIntervalSince(created) > 90 * 86_400
        return self == .old ? isOlder : !isOlder
    }
}

struct MigrationMediaFile: Identifiable, Equatable, Sendable {
    let components: [String]
    let stamp: MediaFileStamp
    let folderCreated: Date?
    var id: String { components.joined(separator: "/") }
}

struct MediaMigrationPlan: Sendable {
    let source: URL
    let destination: URL
    let sourceIdentity: MediaDirectoryID
    let destinationIdentity: MediaDirectoryID
    private(set) var files: [MigrationMediaFile]
    let unreadable: [String]
    let scannedAt = Date()
    var bytes: Int64 { files.reduce(0) { $0 + $1.stamp.bytes } }

    func selectableIDs(verified: Bool, receipts: [String: MediaCopyReceipt], removed: Set<String>) -> Set<String> {
        Set(files.compactMap { file in
            guard !removed.contains(file.id), (receipts[file.id] != nil) == verified else { return nil }
            return file.id
        })
    }

    func selectedFiles(_ selection: Set<String>, excluding removed: Set<String>) -> [MigrationMediaFile] {
        files.filter { selection.contains($0.id) && !removed.contains($0.id) }
    }

    func filtered(by age: ChatMediaFolderAge) -> Self {
        guard age != .all else { return self }
        var visible = self
        visible.files = files.filter { age.includes($0.folderCreated, asOf: scannedAt) }
        return visible
    }
}

struct MediaDirectoryID: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

struct MediaCopyReceipt: Equatable, Sendable {
    let destinationStamp: MediaFileStamp
    let content: FileContentDigest
    var sha256: SHA256.Digest { content.sha256 }
}

// The sheet's identity, file list and verification records must travel together.
// A new preview, selection or copy requires a new confirmation.
struct MediaOriginalsReview: Identifiable, Sendable {
    let id = UUID()
    let plan: MediaMigrationPlan
    let files: [MigrationMediaFile]
    private let receipts: [String: MediaCopyReceipt]

    init?(plan: MediaMigrationPlan, selection: Set<String>, receipts: [String: MediaCopyReceipt], removed: Set<String>) {
        let files = plan.selectedFiles(selection, excluding: removed).filter { receipts[$0.id] != nil }
        guard !files.isEmpty else { return nil }
        self.plan = plan
        self.files = files
        self.receipts = receipts
    }

    func matches(_ current: MediaMigrationPlan?, selection: Set<String>,
                 receipts currentReceipts: [String: MediaCopyReceipt], removed: Set<String>) -> Bool {
        guard let current, current.scannedAt == plan.scannedAt,
              current.sourceIdentity == plan.sourceIdentity, current.destinationIdentity == plan.destinationIdentity,
              let next = Self(plan: current, selection: selection, receipts: currentReceipts, removed: removed)
        else { return false }
        return files == next.files && files.allSatisfy { receipts[$0.id] == currentReceipts[$0.id] }
    }
}

struct MediaMigrationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static let spelling = Self("The file or folder name differs in spelling or case. Check both paths before copying again.")
}

private func systemError(_ path: String, _ code: Int32 = errno) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
}

private func metadata(_ handle: FileHandle) throws -> stat {
    var info = stat()
    guard fstat(handle.fileDescriptor, &info) == 0 else { throw systemError("Open file") }
    return info
}

private func safeName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
}

private struct MediaChangeTime: Equatable {
    let seconds: Int
    let nanoseconds: Int

    init(_ info: stat) {
        seconds = info.st_ctimespec.tv_sec
        nanoseconds = info.st_ctimespec.tv_nsec
    }
}

// Case-insensitive volumes can resolve two distinct source paths to a single copy.
// Check the name on the opened object, allowing equivalent Unicode normalization.
private func requireName(_ expected: String, of handle: FileHandle) throws {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let result = buffer.withUnsafeMutableBufferPointer { fcntl(handle.fileDescriptor, F_GETPATH, $0.baseAddress!) }
    guard result == 0 else { throw systemError(expected) }
    guard let path = String(validatingCString: buffer), let name = path.split(separator: "/").last, name == expected else {
        throw MediaMigrationError.spelling
    }
}

private struct MediaDirectory {
    let handle: FileHandle
    let ancestors: [MediaDirectoryID]
    var id: MediaDirectoryID { ancestors[ancestors.count - 1] }

    static func open(_ url: URL) throws -> Self {
        let components = url.pathComponents
        guard url.isFileURL, components.first == "/", components.dropFirst().allSatisfy(safeName) else {
            throw MediaMigrationError("Choose an absolute directory without relative components.")
        }
        let fd = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw systemError("/") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var directory = try Self(handle: handle, ancestors: [MediaDirectoryID(metadata(handle))])
        for component in components.dropFirst() { directory = try directory.child(component, create: false) }
        return directory
    }

    func child(_ component: String, create: Bool) throws -> Self {
        guard safeName(component) else { throw MediaMigrationError("Invalid directory component.") }
        let parentFD = handle.fileDescriptor
        let flags = O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC
        var fd = openat(parentFD, component, flags)
        if fd < 0, errno == ENOENT, create {
            guard mkdirat(parentFD, component, 0o700) == 0 || errno == EEXIST else { throw systemError(component) }
            fd = openat(parentFD, component, flags)
        }
        guard fd >= 0 else { throw systemError(component) }
        let next = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try Self(handle: next, ancestors: ancestors + [MediaDirectoryID(metadata(next))])
    }

    func parent(of file: MigrationMediaFile, create: Bool = false) throws -> Self {
        guard !file.components.isEmpty, file.components.allSatisfy(safeName) else {
            throw MediaMigrationError("Invalid relative file path.")
        }
        return try file.components.dropLast().reduce(self) { parent, name in
            let child = try parent.child(name, create: create)
            try requireName(name, of: child.handle)
            return child
        }
    }

    func regularFile(_ name: String, matching expected: MediaFileStamp, independent: Bool = false,
                     unchangedSince: MediaChangeTime? = nil) throws -> FileHandle {
        guard safeName(name) else { throw MediaMigrationError("Invalid filename.") }
        let fd = openat(handle.fileDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw systemError(name) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let info = try metadata(file)
        guard info.st_mode & S_IFMT == S_IFREG, MediaFileStamp(info) == expected else {
            throw MediaMigrationError("The file changed since review. Preview the folders again.")
        }
        if independent && info.st_nlink != 1 {
            throw MediaMigrationError("Choose an independent copy, not a link.")
        }
        if info.st_nlink > 1 {
            try requireLinkedName(name, inode: info.st_ino)
        } else {
            try requireName(name, of: file)
        }
        if let unchangedSince, MediaChangeTime(info) != unchangedSince {
            throw MediaMigrationError("Content changed. The original is still in place.")
        }
        return file
    }

    // F_GETPATH can report a different hard link. Match this directory entry
    // against both the selected spelling and the inode that was just opened.
    private func requireLinkedName(_ name: String, inode: ino_t) throws {
        let fd = openat(handle.fileDescriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw systemError(name) }
        guard let stream = fdopendir(fd) else {
            let failure = systemError(name)
            close(fd)
            throw failure
        }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            try Task.checkCancellation()
            guard entry.pointee.d_ino == inode else { continue }
            let size = Int(entry.pointee.d_namlen) + 1
            let spelling = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: size) { String(validatingCString: $0) }
            }
            if spelling == name { return }
        }
        throw MediaMigrationError.spelling
    }
}

enum ChatMediaMigration {
    static func folderPath(_ url: URL) throws -> URL {
        // Validate the original spelling before standardization can erase a "..".
        // Expand only the built-in macOS root aliases. Directory traversal still
        // rejects symbolic links component-by-component using O_NOFOLLOW.
        let components = url.pathComponents
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              components.first == "/", components.dropFirst().allSatisfy(safeName) else {
            throw MediaMigrationError("Choose an absolute directory without relative components.")
        }
        return InventoryItem.physicalSystemPath(url)
    }

    static func readableDirectory(_ url: URL) throws -> MediaDirectoryID? {
        do {
            let directory = try MediaDirectory.open(url)
            guard faccessat(directory.handle.fileDescriptor, ".", R_OK | X_OK, 0) == 0 else {
                throw systemError(url.path)
            }
            return directory.id
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == ENOENT {
            return nil
        }
    }

    static func preview(source: URL, destination: URL, includeChatData: Bool = false, choice: ChatMediaChoice? = nil) throws -> MediaMigrationPlan {
        let source = try folderPath(source), destination = try folderPath(destination)
        if let choice, try folderPath(choice.account).path != source.path {
            throw MediaMigrationError("This category belongs to a different account.")
        }
        let roots = try directoryPair(source: source, destination: destination)
        if let choice, choice.identity != roots.0.id {
            throw MediaMigrationError("This account folder changed. Discover account folders again.")
        }
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]
        var unreadable: [String] = []
        guard let walk = FileManager.default.enumerator(at: source, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, _ in
                unreadable.append(url.path)
                return true
            }) else { throw MediaMigrationError("The source folder could not be read.") }
        var files: [MigrationMediaFile] = []
        var folderDates: [[String]: Date] = [:]
        let rootComponents = source.standardizedFileURL.pathComponents
        for case let url as URL in walk {
            try Task.checkCancellation()
            do {
                let values = try url.resourceValues(forKeys: Set(keys))
                // FileManager already skips package descendants and does not descend through symlinks.
                // Calling skipDescendants() on a leaf can suppress an unrelated following directory.
                let components = url.standardizedFileURL.pathComponents
                guard components.starts(with: rootComponents) else { continue }
                let names = Array(components.dropFirst(rootComponents.count))
                guard values.isSymbolicLink != true, values.isPackage != true,
                      !names.isEmpty, names.allSatisfy(safeName) else { continue }
                if values.isDirectory == true {
                    if let choice {
                        if !choice.traverses(names) { walk.skipDescendants() }
                        else if choice.mediaFolder(containing: names) == names {
                            folderDates[names] = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
                        }
                    }
                    continue
                }
                var folderCreated: Date?
                if let choice {
                    guard let folder = choice.mediaFolder(containing: Array(names.dropLast())) else { continue }
                    folderCreated = folderDates[folder]
                }
                let ext = url.pathExtension.lowercased()
                let type = UTType(filenameExtension: ext)
                let included: Bool
                switch choice?.category {
                case .images: included = type?.conforms(to: .image) == true
                case .videos: included = type?.conforms(to: .movie) == true
                case .documents: included = ["pdf","txt","rtf","doc","docx","xls","xlsx","ppt","pptx","odt","ods","odp","csv"].contains(ext)
                case nil:
                    included = type.map { $0.conforms(to: .image) || $0.conforms(to: .audio) || $0.conforms(to: .movie) } ?? false
                        || ["silk","amr","aud"].contains(ext)
                }
                guard included || (includeChatData && ext == "dat") else { continue }
                var info = stat()
                guard lstat(url.path, &info) == 0 else { throw systemError(url.path) }
                guard info.st_mode & S_IFMT == S_IFREG else { continue }
                files.append(MigrationMediaFile(components: names, stamp: MediaFileStamp(info), folderCreated: folderCreated))
            } catch { unreadable.append(url.path) }
        }
        return MediaMigrationPlan(source: source, destination: destination, sourceIdentity: roots.0.id,
            destinationIdentity: roots.1.id, files: files.sorted { $0.id < $1.id }, unreadable: unreadable)
    }

    private static func transfer(_ source: FileHandle, to destination: FileHandle, name: String,
                                 progress: Progress?) throws {
        try Task.checkCancellation()
        guard let state = copyfile_state_alloc() else { throw systemError(name) }
        defer { copyfile_state_free(state) }
        // fcopyfile calls this synchronously after each write. Continuing on COPYFILE_ERR retries the failed write.
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            guard stage != COPYFILE_ERR, !Task.isCancelled else { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let state, let context {
                var copied: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                    Unmanaged<Progress>.fromOpaque(context).takeUnretainedValue().completedUnitCount = copied
                }
            }
            return Task.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB),
                                 unsafeBitCast(callback, to: UnsafeRawPointer.self)) == 0 else { throw systemError(name) }
        if let progress {
            guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX),
                                     Unmanaged.passUnretained(progress).toOpaque()) == 0 else { throw systemError(name) }
        }
        let result = withExtendedLifetime(progress) {
            fcopyfile(source.fileDescriptor, destination.fileDescriptor, state, copyfile_flags_t(COPYFILE_ALL))
        }
        let code = errno
        try Task.checkCancellation()
        guard result == 0 else { throw systemError(name, code) }
    }

    static func copy(_ file: MigrationMediaFile, in plan: MediaMigrationPlan,
                     progress: Progress? = nil) throws -> MediaCopyReceipt {
        try Task.checkCancellation()
        let (sourceRoot, destinationRoot) = try verifiedRoots(plan)
        let sourceParent = try sourceRoot.parent(of: file)
        let name = file.components.last!
        let source = try sourceParent.regularFile(name, matching: file.stamp)
        let sourceVersion = try MediaChangeTime(metadata(source))
        let destinationParent = try destinationRoot.parent(of: file, create: true)
        let parentFD = destinationParent.handle.fileDescriptor
        var info = stat()
        if fstatat(parentFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            throw MediaMigrationError("An item already exists here. Verify existing copies or choose another destination.")
        }
        guard errno == ENOENT else { throw systemError(name) }
        let stage = ".naveway-" + UUID().uuidString
        let fd = openat(parentFD, stage, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError(stage) }
        let temporary = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        func ownsStagingPath() -> Bool {
            var current = stat()
            guard let opened = try? metadata(temporary),
                  fstatat(parentFD, stage, &current, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
            return current.st_dev == opened.st_dev && current.st_ino == opened.st_ino
        }
        var published = false
        defer {
            if !published && ownsStagingPath() { _ = unlinkat(parentFD, stage, 0) }
            withExtendedLifetime(destinationParent) {}
        }
        try transfer(source, to: temporary, name: name, progress: progress)
        try temporary.synchronize()
        let stagedVersion = try MediaChangeTime(metadata(temporary))
        let digest = try FileContentDigest(reading: source, progress: progress)
        guard try FileContentDigest(reading: temporary, progress: progress) == digest,
              try MediaFileStamp(metadata(source)) == file.stamp else {
            throw MediaMigrationError("The copy could not be verified. The original is still in place.")
        }
        let stamp = try MediaFileStamp(metadata(temporary))
        let finalRoots = try verifiedRoots(plan)
        let currentParent = try finalRoots.1.parent(of: file)
        guard currentParent.id == destinationParent.id else { throw MediaMigrationError("The destination folder changed.") }
        _ = try finalRoots.0.parent(of: file).regularFile(name, matching: file.stamp, unchangedSince: sourceVersion)
        let finalStage = try metadata(temporary)
        guard ownsStagingPath(), finalStage.st_nlink == 1, MediaChangeTime(finalStage) == stagedVersion else {
            throw MediaMigrationError("The copy could not be verified. The original is still in place.")
        }
        try Task.checkCancellation()
        guard renameatx_np(parentFD, stage, parentFD, name, UInt32(RENAME_EXCL)) == 0 else { throw systemError(name) }
        published = true
        _ = try currentParent.regularFile(name, matching: stamp, independent: true)
        return MediaCopyReceipt(destinationStamp: stamp, content: digest)
    }

    static func verifyExistingCopy(_ file: MigrationMediaFile, in plan: MediaMigrationPlan,
                                   progress: Progress? = nil) throws -> MediaCopyReceipt {
        try Task.checkCancellation()
        let roots = try verifiedRoots(plan)
        let origin = try roots.0.parent(of: file)
        let name = file.components.last!
        let source = try origin.regularFile(name, matching: file.stamp)
        let directory: MediaDirectory
        var info = stat()
        do {
            directory = try roots.1.parent(of: file)
            guard fstatat(directory.handle.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw systemError(name)
            }
        } catch let error as MediaMigrationError {
            throw error
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            throw MediaMigrationError("No matching copy was found at the destination.")
        } catch {
            throw MediaMigrationError("Could not read the existing copy. Check the destination and access permissions.")
        }
        let stamp = MediaFileStamp(info)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              stamp.device != file.stamp.device || stamp.inode != file.stamp.inode else {
            throw MediaMigrationError("Choose an independent copy, not a link.")
        }
        guard stamp.bytes == file.stamp.bytes else {
            throw MediaMigrationError("The existing copy differs from the original. Both files were left in place.")
        }
        let copy = try directory.regularFile(name, matching: stamp, independent: true)
        let versions = try (MediaChangeTime(metadata(source)), MediaChangeTime(metadata(copy)))
        let digest = try FileContentDigest(reading: source, progress: progress)
        guard try FileContentDigest(reading: copy, progress: progress) == digest else {
            throw MediaMigrationError("The existing copy differs from the original. Both files were left in place.")
        }
        try Task.checkCancellation()
        // A long read can outlive either path. Bind the receipt to the files still in the reviewed folders.
        let current = try verifiedRoots(plan)
        _ = try current.0.parent(of: file).regularFile(name, matching: file.stamp, unchangedSince: versions.0)
        _ = try current.1.parent(of: file).regularFile(name, matching: stamp, independent: true, unchangedSince: versions.1)
        return MediaCopyReceipt(destinationStamp: stamp, content: digest)
    }

    static func retainedReceipts(_ receipts: [String: MediaCopyReceipt], from previous: MediaMigrationPlan?,
                                 in plan: MediaMigrationPlan) throws -> [String: MediaCopyReceipt] {
        guard !receipts.isEmpty, let previous, plan.sourceIdentity == previous.sourceIdentity,
              plan.destinationIdentity == previous.destinationIdentity else { return [:] }
        let stamps = Dictionary(uniqueKeysWithValues: previous.files.map { ($0.id, $0.stamp) })
        let roots = try verifiedRoots(plan)
        var retained: [String: MediaCopyReceipt] = [:]
        for file in plan.files {
            try Task.checkCancellation()
            guard let receipt = receipts[file.id], stamps[file.id] == file.stamp else { continue }
            do {
                _ = try verifyContents(file, receipt: receipt, roots: roots)
                retained[file.id] = receipt
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        try Task.checkCancellation()
        _ = try verifiedRoots(plan)
        return retained
    }

    private static func verifyContents(_ file: MigrationMediaFile, receipt: MediaCopyReceipt,
                                       roots: (MediaDirectory, MediaDirectory),
                                       progress: Progress? = nil) throws -> (source: MediaChangeTime, copy: MediaChangeTime) {
        let name = file.components.last!
        let source = try roots.0.parent(of: file).regularFile(name, matching: file.stamp)
        let copy = try roots.1.parent(of: file).regularFile(name, matching: receipt.destinationStamp, independent: true)
        let versions = try (MediaChangeTime(metadata(source)), MediaChangeTime(metadata(copy)))
        guard try FileContentDigest(reading: source, progress: progress) == receipt.content,
              try FileContentDigest(reading: copy, progress: progress) == receipt.content else {
            throw MediaMigrationError("Content changed. The original is still in place.")
        }
        try Task.checkCancellation()
        _ = try roots.0.parent(of: file).regularFile(name, matching: file.stamp, unchangedSince: versions.0)
        _ = try roots.1.parent(of: file).regularFile(name, matching: receipt.destinationStamp,
                                                    independent: true, unchangedSince: versions.1)
        return versions
    }

    @discardableResult
    static func trashVerifiedOriginal(_ file: MigrationMediaFile, receipt: MediaCopyReceipt,
        in plan: MediaMigrationPlan, journal: TrashRecoveryJournal? = nil, progress: Progress? = nil,
        checkBeforeMove: () throws -> Void = {},
        trash: ((URL) throws -> URL?)? = nil) throws -> TrashRecovery.Receipt? {
        let roots = try verifiedRoots(plan)
        let sourceURL = file.components.reduce(plan.source) { $0.appendingPathComponent($1) }
        let destinationURL = file.components.reduce(plan.destination) { $0.appendingPathComponent($1) }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var operationError: Error?
        var trashed: TrashRecovery.Receipt?
        coordinator.coordinate(readingItemAt: destinationURL, options: [], writingItemAt: sourceURL, options: .forMoving,
            error: &coordinationError) { destination, original in
            do {
                guard original.path == sourceURL.path, destination.path == destinationURL.path else {
                    throw MediaMigrationError("A selected file moved. Preview the folders again.")
                }
                let name = file.components.last!
                let versions = try verifyContents(file, receipt: receipt, roots: roots, progress: progress)
                try Task.checkCancellation()
                try checkBeforeMove()
                // Reopen both paths after the app check, including edits that restored the modification date.
                let current = try verifiedRoots(plan)
                _ = try current.1.parent(of: file).regularFile(name, matching: receipt.destinationStamp,
                                                             independent: true, unchangedSince: versions.copy)
                let confirmed = try current.0.parent(of: file).regularFile(name, matching: file.stamp,
                                                                         unchangedSince: versions.source)
                guard let reviewed = InventoryItem(url: original),
                      reviewed.matchesVersion(of: try metadata(confirmed)) else {
                    throw TrashRecovery.Failure.reviewedItemChanged
                }
                try Task.checkCancellation()
                trashed = try TrashRecovery.move(original, journal: journal, reviewed: reviewed, using: trash)
            } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
        return trashed
    }

    private static func directoryPair(source: URL, destination: URL) throws -> (MediaDirectory, MediaDirectory) {
        let a = try MediaDirectory.open(source)
        let b = try MediaDirectory.open(destination)
        guard !a.ancestors.contains(b.id), !b.ancestors.contains(a.id) else {
            throw MediaMigrationError("Choose separate folders. Neither folder can contain the other.")
        }
        return (a, b)
    }

    private static func verifiedRoots(_ plan: MediaMigrationPlan) throws -> (MediaDirectory, MediaDirectory) {
        let pair = try directoryPair(source: plan.source, destination: plan.destination)
        guard pair.0.id == plan.sourceIdentity, pair.1.id == plan.destinationIdentity else {
            throw MediaMigrationError("A chosen folder was replaced. Preview the folders again.")
        }
        return pair
    }
}
