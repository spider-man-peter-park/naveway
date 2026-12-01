import AppKit
import CoreGraphics
import Darwin
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct WindowSetWindow: Identifiable {
    let id: CGWindowID
    let processID: pid_t
    let label: String

    init?(window: SCWindow, ownPID: pid_t) {
        guard let owner = window.owningApplication,
              let option = RecordingWindowOption(window: window, recordingPID: ownPID) else { return nil }
        id = option.id
        processID = owner.processID
        label = option.label
    }

    func matches(id: CGWindowID, owner: pid_t?) -> Bool {
        self.id == id && owner == processID
    }
}

struct WindowSetBudget {
    static let windowLimit = 8
    private static let edgeLimit = 30_000
    private static let pixelLimit = 50_000_000

    private(set) var pixelsUsed = 0

    func admits(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= Self.edgeLimit && height <= Self.edgeLimit
            && width <= (Self.pixelLimit - pixelsUsed) / height
    }

    mutating func record(width: Int, height: Int) -> Bool {
        guard admits(width: width, height: height) else { return false }
        pixelsUsed += width * height
        return true
    }
}

enum WindowSetCaptureError: LocalizedError {
    case tooManyWindows
    case unavailable
    case oversized
    case cannotEncode

    var errorDescription: String? {
        switch self {
        case .tooManyWindows: "Select one to eight windows."
        case .unavailable: "This window is no longer available."
        case .oversized: "This window would exceed the group’s pixel budget."
        case .cannotEncode: "The window’s PNG could not be written."
        }
    }
}

@MainActor
enum WindowSetCapture {
    struct ExportResult {
        let folder: URL?
        let saved: Int
        let failures: [String]
        let cancelled: Bool
    }

    static func available() async throws -> [WindowSetWindow] {
        try requireScreenAccess()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { WindowSetWindow(window: $0, ownPID: ownPID) }
            .sorted {
                $0.label == $1.label ? $0.id < $1.id : $0.label.localizedStandardCompare($1.label) == .orderedAscending
            }
    }

    static func export(_ windows: [WindowSetWindow], parent: URL) async throws -> ExportResult {
        guard !windows.isEmpty, windows.count <= WindowSetBudget.windowLimit else {
            throw WindowSetCaptureError.tooManyWindows
        }
        try requireScreenAccess()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let folder = parent.appendingPathComponent("Naveway Windows " + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var budget = WindowSetBudget()
        var saved = 0
        var failures: [String] = []
        var cancelled = false
        for request in windows {
            if Task.isCancelled {
                cancelled = true
                break
            }
            do {
                guard let window = content.windows.first(where: {
                    request.matches(id: $0.windowID, owner: $0.owningApplication?.processID)
                }), WindowSetWindow(window: window, ownPID: ProcessInfo.processInfo.processIdentifier) != nil else {
                    throw WindowSetCaptureError.unavailable
                }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let scale = CGFloat(filter.pointPixelScale)
                let size = filter.contentRect.size
                let width = try pixelCount(size.width * scale)
                let height = try pixelCount(size.height * scale)
                guard budget.admits(width: width, height: height) else { throw WindowSetCaptureError.oversized }
                let config = SCStreamConfiguration()
                config.width = width
                config.height = height
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                try Task.checkCancellation()
                var nextBudget = budget
                guard nextBudget.record(width: image.width, height: image.height) else {
                    throw WindowSetCaptureError.oversized
                }
                let destination = folder.appendingPathComponent(String(format: "Window %02d.png", saved + 1))
                try await Task.detached(priority: .userInitiated) { try writePNG(image, to: destination) }.value
                saved += 1
                budget = nextBudget
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                failures.append("\(request.label) — \(error.localizedDescription)")
            }
        }
        if saved == 0 { _ = rmdir(folder.path) }
        return ExportResult(folder: saved > 0 ? folder : nil, saved: saved, failures: failures,
                            cancelled: cancelled || Task.isCancelled)
    }

    private static func pixelCount(_ value: CGFloat) throws -> Int {
        guard value.isFinite, value > 0, value <= 30_000 else { throw WindowSetCaptureError.oversized }
        return Int(value.rounded(.up))
    }

    private static func requireScreenAccess() throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw RecordingSourceError.permission
        }
    }

    private nonisolated static func writePNG(_ image: CGImage, to url: URL) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent(".partial-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        guard let output = CGImageDestinationCreateWithURL(staging as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw WindowSetCaptureError.cannotEncode }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw WindowSetCaptureError.cannotEncode }
        try FileManager.default.moveItem(at: staging, to: url)
    }
}
