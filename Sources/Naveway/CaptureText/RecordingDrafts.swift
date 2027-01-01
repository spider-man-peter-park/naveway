import AVFoundation
import Darwin
import Foundation
import UniformTypeIdentifiers

enum VideoRecordingFormat: String, CaseIterable {
    case mp4, mov
    var avType: AVFileType { self == .mp4 ? .mp4 : .mov }
    var contentType: UTType { self == .mp4 ? .mpeg4Movie : .quickTimeMovie }
    var draftName: String { "Naveway Recording." + rawValue }
}

enum RecordingFrameRate: Int32, CaseIterable {
    case fps15 = 15, fps24 = 24, fps30 = 30, fps60 = 60
    var interval: CMTime { CMTime(value: 1, timescale: rawValue) }
}

struct RecordingDrafts: Sendable {
    // Keep the save panel and the share provider aligned with AVAssetWriter.
    // The general MPEG-4 audio type can suggest .mp4 and misses M4A-only readers.
    static let audioContentType = UTType(AVFileType.m4a.rawValue) ?? .mpeg4Audio

    struct Entry: Identifiable, Equatable, Sendable {
        let id: URL
        let file: RecordingHandoffFile

        var isCurrent: Bool { RecordingHandoffFile(url: id) == file }
    }

    struct Changed: LocalizedError {
        var errorDescription: String? { "This draft changed. Review the refreshed list and try again." }
    }

    struct ExportedFile: Sendable {
        let file: RecordingHandoffFile
        let outcome: SaveOutcome
    }

    struct ExportChanged: LocalizedError {
        var errorDescription: String? { "The exported file changed. Your original recording is still in Drafts." }
    }

    enum SaveOutcome: Equatable, Sendable {
        case saved, savedWithDraftCleanupFailure

        var messageKey: String {
            switch self {
            case .saved: "Saved %@."
            case .savedWithDraftCleanupFailure: "Saved %@. The original draft could not be removed."
            }
        }
    }

    let root: URL
    private var files: FileManager { .default }
    private let filename: String

    init(root: URL, filename: String = "Naveway Recording.mp4") {
        self.root = root
        self.filename = filename
    }

    static func applicationStorage() throws -> Self {
        try applicationStorage(folder: "Recording Drafts", filename: "Naveway Recording.mp4")
    }

    static func microphoneStorage() throws -> Self {
        try applicationStorage(folder: "Microphone Drafts", filename: "Naveway Audio.m4a")
    }

    private static func applicationStorage(folder: String, filename: String) throws -> Self {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return Self(root: base.appendingPathComponent("Naveway/\(folder)", isDirectory: true), filename: filename)
    }

    private var allowedNames: [String] {
        filename == VideoRecordingFormat.mp4.draftName ? VideoRecordingFormat.allCases.map(\.draftName) : [filename]
    }

    func create(format: VideoRecordingFormat? = nil) throws -> URL {
        let name = format?.draftName ?? filename
        guard allowedNames.contains(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent(name)
    }

    func first() -> URL? { entries().first?.id }

    func entries() -> [Entry] {
        let dates: Set<URLResourceKey> = [.creationDateKey]
        let listedRoot = root.resolvingSymlinksInPath()
        let folders = (try? files.contentsOfDirectory(at: listedRoot, includingPropertiesForKeys: Array(dates))) ?? []
        return folders.filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: dates).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: dates).creationDate) ?? .distantPast
                return a == b ? $0.path < $1.path : a < b
            }
            .flatMap { folder in allowedNames.map { root.appendingPathComponent(folder.lastPathComponent).appendingPathComponent($0) } }
            .compactMap { url in
                guard isDraft(url), let file = RecordingHandoffFile(url: url) else { return nil }
                return Entry(id: url, file: file)
            }
    }

    func containsData(_ draft: URL) -> Bool {
        guard isDraft(draft) else { return false }
        let values = try? draft.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true && (values?.fileSize ?? 0) > 0
    }

    @discardableResult
    func save(_ draft: URL, to destination: URL) throws -> SaveOutcome {
        guard isDraft(draft), let file = RecordingHandoffFile(url: draft) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return try save(Entry(id: draft, file: file), to: destination)
    }

    @discardableResult
    func save(_ entry: Entry, to destination: URL) throws -> SaveOutcome {
        try export(entry, to: destinationForSave(destination)).outcome
    }

    func destinationForSave(_ destination: URL) throws -> CaptureExport.Destination {
        guard destination.isFileURL,
              !destination.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try validateParent(of: destination)
        return try CaptureExport.Destination(destination)
    }

    private func validateParent(of destination: URL) throws {
        // Resolving a path with a nonexistent leaf can leave an intermediate
        // symlink or case alias intact. Compare the existing parent with the
        // draft store, including when both names identify the same directory.
        let storage = root.resolvingSymlinksInPath()
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        var relationship = FileManager.URLRelationship.other
        try files.getRelationship(&relationship, ofDirectoryAt: storage, toItemAt: parent)
        guard relationship == .other else { throw CocoaError(.fileWriteInvalidFileName) }
    }

    func export(_ entry: Entry, to destination: CaptureExport.Destination, coordinator: NSFileCoordinator? = nil) throws -> ExportedFile {
        func validate() throws {
            guard isDraft(entry.id), entry.isCurrent else { throw Changed() }
            try validateParent(of: destination.url)
        }
        try validate()
        var prepared: RecordingHandoffFile?
        try destination.write(coordinator: coordinator, validateSource: validate) { staging in
            let fd = open(entry.id.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw Changed() }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            guard RecordingHandoffFile(url: entry.file.url, descriptor: fd) == entry.file else { throw Changed() }

            // Keep memory bounded and allow the user to stop a long copy before publication.
            var remaining = entry.file.bytes
            while remaining > 0 {
                try Task.checkCancellation()
                try autoreleasepool {
                    let count = Int(min(remaining, 1024 * 1024))
                    guard let chunk = try input.read(upToCount: count), !chunk.isEmpty else { throw Changed() }
                    try staging.write(contentsOf: chunk)
                    remaining -= off_t(chunk.count)
                }
            }
            prepared = RecordingHandoffFile(url: destination.url, descriptor: staging.fileDescriptor)
            guard prepared?.bytes == entry.file.bytes else { throw ExportChanged() }
            try validate()
        }
        guard let delivered = prepared?.relocated(to: destination.url) else { throw ExportChanged() }
        do { try discard(entry) }
        catch { return ExportedFile(file: delivered, outcome: .savedWithDraftCleanupFailure) }
        return ExportedFile(file: delivered, outcome: .saved)
    }

    func discard(_ entry: Entry) throws {
        guard entry.isCurrent else { throw Changed() }
        try discard(entry.id)
    }

    func discard(_ draft: URL) throws {
        guard isDraft(draft) else { throw CocoaError(.fileWriteInvalidFileName) }
        let directory = draft.deletingLastPathComponent()
        if let info = try InventoryItem.attributes(at: draft) {
            guard info.st_mode & S_IFMT == S_IFREG else { throw Changed() }
            guard unlink(draft.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        // A recovery folder may contain another format or an unrelated file.
        _ = rmdir(directory.path)
    }

    private func isDraft(_ draft: URL) -> Bool {
        let directory = draft.deletingLastPathComponent()
        return allowedNames.contains(draft.lastPathComponent)
            && UUID(uuidString: directory.lastPathComponent) != nil
            && directory.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
            && directory.resolvingSymlinksInPath().path
                == root.resolvingSymlinksInPath().appendingPathComponent(directory.lastPathComponent).path
    }
}
