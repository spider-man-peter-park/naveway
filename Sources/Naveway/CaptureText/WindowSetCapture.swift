import AppKit
import CoreGraphics
import Darwin
import ScreenCaptureKit

struct WindowSetWindow: Identifiable {
    let id: CGWindowID
    let processID: pid_t
    let label: String
    private(set) var owner: WindowPickerOwner? = nil
    var identity: CaptureWindowIdentity { .init(id: id, owner: processID) }
}

extension WindowSetWindow {
    @MainActor init?(window: SCWindow, ownPID: pid_t) {
        guard let owner = window.owningApplication, let instance = WindowPickerOwner.current(owner.processID),
              let option = RecordingWindowOption(window: window, recordingPID: ownPID) else { return nil }
        id = option.id
        processID = owner.processID
        label = option.label
        self.owner = instance
    }

    func matches(id: CGWindowID, owner: pid_t?) -> Bool {
        self.id == id && owner == processID
    }

    func isCurrent(in windows: [CaptureWindowCandidate], instance: WindowPickerOwner?) -> Bool {
        guard let owner, owner == instance else { return false }
        return windows.contains { $0.isNormal && $0.identity == identity }
    }

    func validate() throws {
        guard isCurrent(in: CaptureWindowCandidate.visible(), instance: WindowPickerOwner.current(processID)) else {
            throw WindowSetCaptureError.unavailable
        }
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
        struct SavedFile {
            let window: WindowSetWindow
            let url: URL
            let item: InventoryItem?
        }

        struct Failure {
            enum Kind { case export, history }
            let window: String
            let reason: String
            var kind: Kind = .export
        }

        let directory: InventoryItem?
        let files: [SavedFile]
        let unsaved: [WindowSetWindow]
        let failures: [Failure]
        let cancelled: Bool

        var folder: URL? { directory?.url }
        var saved: Int { files.count }
        var selected: Int { saved + unsaved.count }
    }

    static func available() async throws -> [WindowSetWindow] {
        guard NavewayPermission.hasScreenCaptureAccess() else { throw RecordingSourceError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { WindowSetWindow(window: $0, ownPID: ownPID) }
            .sorted {
                $0.label == $1.label ? $0.id < $1.id : $0.label.localizedStandardCompare($1.label) == .orderedAscending
            }
    }

    static func export(_ windows: [WindowSetWindow], parent: URL, includesCursor: Bool = false,
                       history: CaptureHistory? = .shared) async throws -> ExportResult {
        guard !windows.isEmpty, windows.count <= WindowSetBudget.windowLimit else {
            throw WindowSetCaptureError.tooManyWindows
        }
        guard NavewayPermission.hasScreenCaptureAccess() else { throw RecordingSourceError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return try await save(windows, parent: parent, history: history) { request, budget in
            try request.validate()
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
            config.showsCursor = includesCursor
            config.ignoreShadowsSingleWindow = true
            let image = try await PinnedDisplayCapture.captureImage(contentFilter: filter, configuration: config)
            try request.validate()
            guard image.width == width, image.height == height else { throw WindowSetCaptureError.unavailable }
            return (image, Double(scale))
        }
    }

    static func save(_ windows: [WindowSetWindow], parent: URL, defaults: UserDefaults = .standard,
                     history: CaptureHistory? = .shared,
                     capture: (WindowSetWindow, WindowSetBudget) async throws -> (image: CGImage, scale: Double)) async throws -> ExportResult {
        try Task.checkCancellation()
        let keepHistory = defaults.bool(forKey: CaptureHistory.preferenceKey)
        let folder = parent.appendingPathComponent("Naveway Windows " + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        guard let directory = InventoryItem(url: folder, directory: true) else { throw WindowSetCaptureError.cannotEncode }
        var budget = WindowSetBudget()
        var files: [ExportResult.SavedFile] = []
        var unsaved: [WindowSetWindow] = []
        var failures: [ExportResult.Failure] = []
        var cancelled = false
        for (index, request) in windows.enumerated() {
            if Task.isCancelled {
                cancelled = true
                unsaved.append(contentsOf: windows[index...])
                break
            }
            do {
                let (image, scale) = try await capture(request, budget)
                try Task.checkCancellation()
                var nextBudget = budget
                guard nextBudget.record(width: image.width, height: image.height) else {
                    throw WindowSetCaptureError.oversized
                }
                let filename = String(format: "Window %02d.png", files.count + 1)
                let writer = Task.detached(priority: .userInitiated) {
                    guard let png = try? CaptureExport.png(image, dpi: scale * 72) else { throw WindowSetCaptureError.cannotEncode }
                    let url = try CaptureExport.writeNewPNG(png, in: folder, named: filename) { info in
                        guard info.st_dev == directory.device, info.st_ino == directory.inode else {
                            throw WindowSetCaptureError.cannotEncode
                        }
                    }
                    return (png, url, InventoryItem(url: url))
                }
                let (png, url, item) = try await withTaskCancellationHandler { try await writer.value } onCancel: { writer.cancel() }
                files.append(.init(window: request, url: url, item: item))
                budget = nextBudget
                if let history, keepHistory, defaults.bool(forKey: CaptureHistory.preferenceKey) {
                    let limit = CaptureHistory.customLimit(defaults.integer(forKey: CaptureHistory.limitKey))
                    do { try await history.add(png, pauseAtCount: limit) }
                    catch CaptureHistory.Failure.full {
                        failures.append(.init(window: request.label, reason: "The PNG was saved, but capture history is full.",
                                              kind: .history))
                    }
                    catch {
                        failures.append(.init(window: request.label,
                                              reason: "Saved the PNG, but could not add it to capture history.",
                                              kind: .history))
                    }
                }
            } catch is CancellationError {
                cancelled = true
                unsaved.append(contentsOf: windows[index...])
                break
            } catch {
                unsaved.append(request)
                failures.append(.init(window: request.label, reason: error.localizedDescription))
            }
        }
        if files.isEmpty, (try? directory.finderSelectionURL()) != nil { _ = rmdir(folder.path) }
        return ExportResult(directory: files.isEmpty ? nil : directory, files: files, unsaved: unsaved, failures: failures,
                            cancelled: cancelled || Task.isCancelled)
    }

    private static func pixelCount(_ value: CGFloat) throws -> Int {
        guard value.isFinite, value > 0, value <= 30_000 else { throw WindowSetCaptureError.oversized }
        return Int(value.rounded(.up))
    }
}
