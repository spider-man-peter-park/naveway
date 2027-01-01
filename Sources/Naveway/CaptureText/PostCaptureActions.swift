import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

enum PostCaptureStep: String, CaseIterable, Identifiable, Codable, Sendable {
    case copyPNG, copyJPEG, copyOCR, pin, save
    var id: Self { self }
    var title: String {
        switch self {
        case .copyPNG: "Copy PNG"
        case .copyJPEG: "Copy JPEG"
        case .copyOCR: "Recognize and copy text"
        case .pin: "Pin image"
        case .save: "Save PNG to folder"
        }
    }
}

struct CaptureSaveFolder: Codable, Equatable, Sendable {
    enum Failure: LocalizedError {
        case notSelected, unavailable

        var errorDescription: String? {
            switch self {
            case .notSelected: "Choose a save folder in After Capture."
            case .unavailable: "Choose the save folder again."
            }
        }
    }

    private struct PersistentIdentity: Codable, Equatable, Sendable {
        let volumeUUID: String
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int

        init?(_ url: URL, info: stat) {
            guard info.st_ino != 0, info.st_birthtimespec.tv_sec > 0,
                  let volume = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else { return nil }
            volumeUUID = volume
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }

        func matches(_ current: Self) -> Bool {
            volumeUUID == current.volumeUUID && inode == current.inode &&
                DirectoryCreationTime.matches(timespec(tv_sec: birthSeconds, tv_nsec: birthNanoseconds),
                                              timespec(tv_sec: current.birthSeconds, tv_nsec: current.birthNanoseconds))
        }
    }

    private struct ResolvedDirectory {
        let url: URL
        let info: stat

        func verify(_ opened: stat) throws {
            guard opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                  DirectoryCreationTime.matches(info.st_birthtimespec, opened.st_birthtimespec) else { throw Failure.unavailable }
        }
    }

    static let manualKey = "capture.manualSaveFolder.v1"
    let bookmark: Data
    let displayPath: String
    private let identity: PersistentIdentity?

    init(_ url: URL) throws {
        guard url.isFileURL else { throw Failure.unavailable }
        let directory = url.resolvingSymlinksInPath().standardizedFileURL
        let info = try Self.directoryInfo(at: directory)
        bookmark = try directory.bookmarkData(options: [], includingResourceValuesForKeys: [.fileResourceIdentifierKey], relativeTo: nil)
        displayPath = url.path
        identity = PersistentIdentity(directory, info: info)
    }

    func resolve() throws -> URL {
        try resolvedDirectory().url
    }

    private func resolvedDirectory() throws -> ResolvedDirectory {
        var stale = false
        guard let target = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                    relativeTo: nil, bookmarkDataIsStale: &stale), target.isFileURL else {
            throw Failure.unavailable
        }
        let url = target.resolvingSymlinksInPath().standardizedFileURL
        let info = try Self.directoryInfo(at: url)
        if let identity {
            guard let current = PersistentIdentity(url, info: info), identity.matches(current) else { throw Failure.unavailable }
        } else if stale {
            // Older bookmarks carry a file identifier. Use it when macOS resolves a stale bookmark.
            let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
            guard let saved = URL.resourceValues(forKeys: keys, fromBookmarkData: bookmark)?.fileResourceIdentifier,
                  let current = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys).fileResourceIdentifier,
                  saved.isEqual(current) else { throw Failure.unavailable }
        }
        return ResolvedDirectory(url: url, info: info)
    }

    fileprivate func savePNG(_ png: Data, named filename: String, resolvesCollision: Bool) throws -> URL {
        let directory = try resolvedDirectory()
        return try CaptureExport.writeNewPNG(png, in: directory.url, named: filename,
                                             resolvesCollision: resolvesCollision, validateDirectory: directory.verify)
    }

    private static func directoryInfo(at url: URL) throws -> stat {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unavailable }
        return info
    }

    static func load(_ data: Data) -> Self? {
        try? JSONDecoder().decode(Self.self, from: data)
    }

    static func sameDirectory(_ first: URL, _ second: URL) -> Bool {
        var firstInfo = stat()
        var secondInfo = stat()
        guard first.isFileURL, second.isFileURL,
              stat(first.path, &firstInfo) == 0, stat(second.path, &secondInfo) == 0,
              firstInfo.st_mode & S_IFMT == S_IFDIR, secondInfo.st_mode & S_IFMT == S_IFDIR else { return false }
        return firstInfo.st_dev == secondInfo.st_dev && firstInfo.st_ino == secondInfo.st_ino
    }
}

struct PostCapturePlan: Codable, Equatable, Sendable {
    static let key = "capture.actionChain.v1"
    var steps: [PostCaptureStep] = []
    var folder: CaptureSaveFolder?
    var jpegCopy: CaptureJPEGOptions?
    var automaticSaveFolder: CaptureSaveFolder? { steps.contains(.save) ? folder : nil }

    static func load(data: Data, legacy: String?) -> Self {
        if var plan = try? JSONDecoder().decode(Self.self, from: data) {
            var seen: Set<PostCaptureStep> = []
            plan.steps = plan.steps.filter { seen.insert($0).inserted }
            return plan
        }
        switch legacy {
        case "Copy PNG": return Self(steps: [.copyPNG])
        case "OCR and Copy Text": return Self(steps: [.copyOCR])
        default: return Self()
        }
    }
}

struct CaptureActionOutcome: Equatable {
    enum Status: Equatable { case finished, cancelled, failed(PostCaptureStep, String) }
    let completed: [PostCaptureStep]
    let status: Status

    func summary(_ localize: (String) -> String) -> String {
        let completed = completed.map { localize($0.title) }.joined(separator: " → ")
        let performed = completed.isEmpty ? "" : String(format: localize("Completed: %@."), completed)
        switch status {
        case .finished: return performed
        case .cancelled: return [performed, localize("Actions cancelled.")].filter { !$0.isEmpty }.joined(separator: " ")
        case let .failed(step, reason): return [performed, String(format: localize("%@ failed: %@"), localize(step.title), localize(reason))].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}

@MainActor
final class PostCaptureClipboard {
    private let board: NSPasteboard
    private var revision: Int
    private var lastWrite: (type: NSPasteboard.PasteboardType, bytes: Data)?

    init(board: NSPasteboard = .general) {
        self.board = board
        revision = board.changeCount
    }

    // Only inspect data written by this chain. Its owner can edit an item in place
    // or add another format without advancing the pasteboard's change count.
    private var isCurrent: Bool {
        guard board.changeCount == revision else { return false }
        guard let lastWrite else { return true }
        guard let items = board.pasteboardItems, items.count == 1, items[0].types == [lastWrite.type],
              items[0].data(forType: lastWrite.type) == lastWrite.bytes else { return false }
        return board.changeCount == revision
    }

    func copyPNG(_ data: Data) throws {
        try Task.checkCancellation()
        guard isCurrent else { throw Failure.imageChanged }
        guard CaptureExport.copyPNG(data, to: board) else { throw CaptureExport.Failure.clipboardWrite }
        lastWrite = (.png, data)
        revision = board.changeCount
    }

    func copyJPEG(_ data: Data, options: CaptureJPEGOptions) async throws {
        try Task.checkCancellation()
        guard isCurrent else { throw CaptureExport.Failure.clipboardChanged }
        let encoded = try await CaptureExport.writeJPEG(data, options: options, to: board) { isCurrent }
        lastWrite = (.init(UTType.jpeg.identifier), encoded)
        revision = board.changeCount
    }

    func recognizeAndCopy(onRecognized: (String) -> Void, recognize: () async throws -> String) async throws {
        try Task.checkCancellation()
        let text = try await recognize()
        try Task.checkCancellation()
        // Keep the result available for an explicit copy if a newer clipboard entry wins.
        onRecognized(text)
        guard isCurrent else { throw Failure.textChanged }
        try ScreenTextCopy.write(text, to: board)
        lastWrite = (.string, Data(text.utf8))
        revision = board.changeCount
    }

    private enum Failure: LocalizedError {
        case textChanged, imageChanged

        var errorDescription: String? {
            switch self {
            case .textChanged: "The clipboard changed. Use Copy Text to copy this result."
            case .imageChanged: "The clipboard changed. Copy the image again from the preview."
            }
        }
    }
}

enum PostCaptureActions {
    @MainActor
    static func run(_ plan: PostCapturePlan, alreadyPinned: Bool = false,
                    perform: (PostCaptureStep) async throws -> Void) async -> CaptureActionOutcome {
        var completed: [PostCaptureStep] = []
        for step in plan.steps {
            do {
                try Task.checkCancellation()
                if step != .pin || !alreadyPinned { try await perform(step) }
                completed.append(step)
            } catch is CancellationError { return .init(completed: completed, status: .cancelled) }
            catch { return .init(completed: completed, status: .failed(step, error.localizedDescription)) }
        }
        return .init(completed: completed, status: .finished)
    }

    static func savePNG(_ bytes: Data, folder: CaptureSaveFolder, filename: String = "Naveway-\(UUID().uuidString).png") throws -> URL {
        try savePNG(bytes, folder: folder, filename: filename, resolvesCollision: false)
    }

    static func savePNG(_ bytes: Data, folder: CaptureSaveFolder, filenameTemplate: String) throws -> URL {
        let filename = CaptureFilenameTemplate.filename(filenameTemplate, format: .png) ?? "Naveway-\(UUID().uuidString).png"
        return try savePNG(bytes, folder: folder, filename: filename, resolvesCollision: true)
    }

    private static func savePNG(_ bytes: Data, folder: CaptureSaveFolder, filename: String, resolvesCollision: Bool) throws -> URL {
        guard !bytes.isEmpty, filename.hasSuffix(".png"), !filename.contains("/"), !filename.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let png = try CaptureExport.encode(bytes, format: .png, resolution: .original)
        return try folder.savePNG(png, named: filename, resolvesCollision: resolvesCollision)
    }
}
