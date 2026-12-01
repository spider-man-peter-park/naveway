import Darwin
import Foundation

enum PostCaptureStep: String, CaseIterable, Identifiable, Codable, Sendable {
    case copyPNG, copyOCR, pin, save
    var id: Self { self }
    var title: String {
        switch self {
        case .copyPNG: "Copy PNG"
        case .copyOCR: "Recognize and copy text"
        case .pin: "Pin image"
        case .save: "Save PNG to folder"
        }
    }
}

struct CaptureSaveFolder: Codable, Equatable, Sendable {
    let bookmark: Data
    let displayPath: String

    init(_ url: URL) throws {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: [.fileResourceIdentifierKey], relativeTo: nil)
        displayPath = url.path
    }

    func resolve() throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw NSError(domain: "Naveway.CaptureActions", code: 2, userInfo: [NSLocalizedDescriptionKey: "Choose the save folder again."])
        }
        return url
    }
}

struct PostCapturePlan: Codable, Equatable, Sendable {
    static let key = "capture.actionChain.v1"
    var steps: [PostCaptureStep] = []
    var folder: CaptureSaveFolder?

    static func load(data: Data, legacy: String?) -> Self {
        if let plan = try? JSONDecoder().decode(Self.self, from: data) {
            var seen: Set<PostCaptureStep> = []
            return Self(steps: plan.steps.filter { seen.insert($0).inserted }, folder: plan.folder)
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

    var summary: String {
        let completed = completed.map(\.title).joined(separator: " → ")
        let performed = completed.isEmpty ? "" : "Completed: \(completed)."
        switch status {
        case .finished: return performed
        case .cancelled: return [performed, "Actions cancelled."].filter { !$0.isEmpty }.joined(separator: " ")
        case let .failed(step, reason): return [performed, "\(step.title) failed: \(reason)"].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}

enum PostCaptureActions {
    @MainActor
    static func run(_ plan: PostCapturePlan, perform: (PostCaptureStep) async throws -> Void) async -> CaptureActionOutcome {
        var completed: [PostCaptureStep] = []
        for step in plan.steps {
            do {
                try Task.checkCancellation()
                try await perform(step)
                completed.append(step)
            } catch is CancellationError { return .init(completed: completed, status: .cancelled) }
            catch { return .init(completed: completed, status: .failed(step, error.localizedDescription)) }
        }
        return .init(completed: completed, status: .finished)
    }

    static func savePNG(_ bytes: Data, folder: CaptureSaveFolder, filename: String = "Naveway-\(UUID().uuidString).png") throws -> URL {
        guard !bytes.isEmpty, filename.hasSuffix(".png"), !filename.contains("/"), !filename.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let png = try CaptureExport.encode(bytes, format: .png, resolution: .original)
        let directory = try folder.resolve()
        let target = directory.appendingPathComponent(filename)
        let tempName = ".naveway-\(UUID().uuidString).tmp"
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(parent) }
        try Task.checkCancellation()
        let fd = openat(parent, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlinkat(parent, tempName, 0) }
        try handle.write(contentsOf: png)
        try handle.synchronize()
        try handle.close()
        try Task.checkCancellation()
        guard renameatx_np(parent, tempName, parent, filename, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: target.path])
        }
        return target
    }
}
