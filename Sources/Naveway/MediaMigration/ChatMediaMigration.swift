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

struct MigrationMediaFile: Identifiable, Sendable {
    let components: [String]
    let stamp: MediaFileStamp
    var id: String { components.joined(separator: "/") }
}

struct MediaMigrationPlan: Sendable {
    let source: URL
    let destination: URL
    let sourceIdentity: MediaDirectoryID
    let destinationIdentity: MediaDirectoryID
    let files: [MigrationMediaFile]
    let unreadable: [String]
    var bytes: Int64 { files.reduce(0) { $0 + $1.stamp.bytes } }
}

struct MediaDirectoryID: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

struct MediaCopyReceipt: Sendable {
    let destinationStamp: MediaFileStamp
    let sha256: SHA256.Digest
}

struct MediaMigrationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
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
        return try file.components.dropLast().reduce(self) { try $0.child($1, create: create) }
    }

    func regularFile(_ name: String, matching expected: MediaFileStamp) throws -> FileHandle {
        guard safeName(name) else { throw MediaMigrationError("Invalid filename.") }
        let fd = openat(handle.fileDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw systemError(name) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let info = try metadata(file)
        guard info.st_mode & S_IFMT == S_IFREG, MediaFileStamp(info) == expected else {
            throw MediaMigrationError("\(name) changed since review. Preview the folders again.")
        }
        return file
    }
}

enum ChatMediaMigration {
    static func preview(source: URL, destination: URL, includeChatData: Bool = false, choice: ChatMediaChoice? = nil) throws -> MediaMigrationPlan {
        if let choice, choice.account.standardizedFileURL.path != source.standardizedFileURL.path {
            throw MediaMigrationError("This category belongs to a different account.")
        }
        let roots = try directoryPair(source: source, destination: destination)
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]
        var unreadable: [String] = []
        guard let walk = FileManager.default.enumerator(at: source, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, _ in
                unreadable.append(url.path)
                return true
            }) else { throw MediaMigrationError("The source folder could not be read.") }
        var files: [MigrationMediaFile] = []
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
                if let choice {
                    if values.isDirectory == true {
                        if !choice.traverses(names) { walk.skipDescendants() }
                        continue
                    }
                    if !choice.contains(names) { continue }
                }
                guard values.isSymbolicLink != true, values.isPackage != true, values.isDirectory != true else { continue }
                guard names.allSatisfy(safeName), !names.isEmpty else { continue }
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
                files.append(MigrationMediaFile(components: names, stamp: MediaFileStamp(info)))
            } catch { unreadable.append(url.path) }
        }
        return MediaMigrationPlan(source: source, destination: destination, sourceIdentity: roots.0.id,
            destinationIdentity: roots.1.id, files: files.sorted { $0.id < $1.id }, unreadable: unreadable)
    }

    static func copy(_ file: MigrationMediaFile, in plan: MediaMigrationPlan) throws -> MediaCopyReceipt {
        let (sourceRoot, destinationRoot) = try verifiedRoots(plan)
        let sourceParent = try sourceRoot.parent(of: file)
        let name = file.components.last!
        let source = try sourceParent.regularFile(name, matching: file.stamp)
        let destinationParent = try destinationRoot.parent(of: file, create: true)
        let parentFD = destinationParent.handle.fileDescriptor
        var info = stat()
        if fstatat(parentFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            throw MediaMigrationError("A destination item already exists. Choose another destination or move the conflict, then retry.")
        }
        guard errno == ENOENT else { throw systemError(name) }
        let stage = ".naveway-" + UUID().uuidString
        let fd = openat(parentFD, stage, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError(stage) }
        let temporary = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            // Only our unpublished staging file is ever unlinked.
            if !published { _ = unlinkat(parentFD, stage, 0) }
            withExtendedLifetime(destinationParent) {}
        }
        try Task.checkCancellation()
        guard fcopyfile(source.fileDescriptor, fd, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else { throw systemError(name) }
        try temporary.synchronize()
        let digest = try hash(source)
        guard try hash(temporary) == digest, try MediaFileStamp(metadata(source)) == file.stamp else {
            throw MediaMigrationError("The copy could not be verified. The original is still in place.")
        }
        let stamp = try MediaFileStamp(metadata(temporary))
        let finalRoots = try verifiedRoots(plan)
        let currentParent = try finalRoots.1.parent(of: file)
        guard currentParent.id == destinationParent.id else { throw MediaMigrationError("The destination folder changed.") }
        _ = try finalRoots.0.parent(of: file).regularFile(name, matching: file.stamp)
        try Task.checkCancellation()
        guard renameatx_np(parentFD, stage, parentFD, name, UInt32(RENAME_EXCL)) == 0 else { throw systemError(name) }
        published = true
        return MediaCopyReceipt(destinationStamp: stamp, sha256: digest)
    }

    static func trashVerifiedOriginal(_ file: MigrationMediaFile, receipt: MediaCopyReceipt,
        in plan: MediaMigrationPlan, trash: (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }) throws {
        let roots = try verifiedRoots(plan)
        let sourceURL = file.components.reduce(plan.source) { $0.appendingPathComponent($1) }
        let destinationURL = file.components.reduce(plan.destination) { $0.appendingPathComponent($1) }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var operationError: Error?
        coordinator.coordinate(readingItemAt: destinationURL, options: [], writingItemAt: sourceURL, options: .forMoving,
            error: &coordinationError) { destination, original in
            do {
                guard original.path == sourceURL.path, destination.path == destinationURL.path else {
                    throw MediaMigrationError("A selected file moved. Preview the folders again.")
                }
                let name = file.components.last!
                let source = try roots.0.parent(of: file).regularFile(name, matching: file.stamp)
                let copy = try roots.1.parent(of: file).regularFile(name, matching: receipt.destinationStamp)
                guard try hash(source) == receipt.sha256, try hash(copy) == receipt.sha256 else {
                    throw MediaMigrationError("Content changed. The original is still in place.")
                }
                let current = try verifiedRoots(plan)
                _ = try current.1.parent(of: file).regularFile(name, matching: receipt.destinationStamp)
                _ = try current.0.parent(of: file).regularFile(name, matching: file.stamp)
                try Task.checkCancellation()
                try trash(original)
            } catch { operationError = error }
        }
        if let error = coordinationError ?? operationError as NSError? { throw error }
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

    private static func hash(_ handle: FileHandle) throws -> SHA256.Digest {
        try handle.seek(toOffset: 0)
        var digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 512 * 1024), !chunk.isEmpty else { break }
            digest.update(data: chunk)
        }
        return digest.finalize()
    }
}
