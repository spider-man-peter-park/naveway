import AppKit
import ScreenCaptureKit

enum RecordingSource: Equatable, Sendable {
    case mainDisplay
    case window(CGWindowID)
    case region(display: CGDirectDisplayID, rect: CGRect)
}

struct RecordingRegionGeometry {
    let sourceRect: CGRect
    let width: Int
    let height: Int

    init?(normalized rect: CGRect, displaySize: CGSize, scale: CGFloat) {
        guard !rect.isInfinite, !rect.isNull,
              [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
               displaySize.width, displaySize.height, scale].allSatisfy(\.isFinite),
              rect.size.width > 0, rect.size.height > 0, scale > 0,
              displaySize.width > 0, displaySize.height > 0,
              displaySize.width * scale <= 30_000, displaySize.height * scale <= 30_000 else { return nil }

        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let selection = rect.intersection(unit)
        guard !selection.isNull, !selection.isEmpty else { return nil }
        let pixelWidth = displaySize.width * scale
        let pixelHeight = displaySize.height * scale
        let x = (selection.minX * pixelWidth).rounded(.down)
        let y = (selection.minY * pixelHeight).rounded(.down)
        width = Int((selection.maxX * pixelWidth).rounded(.down) - x) / 2 * 2
        height = Int((selection.maxY * pixelHeight).rounded(.down) - y) / 2 * 2
        guard width >= 16, height >= 16 else { return nil }
        sourceRect = CGRect(x: x / scale, y: y / scale,
                            width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    }
}

struct RecordingConfiguration {
    let filter: SCContentFilter
    let width: Int
    let height: Int
    var sourceRect: CGRect? = nil
}

struct RecordingWindowOption: Identifiable, Equatable {
    let id: CGWindowID
    let appName: String
    let title: String
    let label: String

    init?(id: CGWindowID, owningPID: pid_t?, appName: String?, title: String?, bounds: CGRect,
          isOnScreen: Bool, layer: Int, recordingPID: pid_t) {
        guard let owningPID, owningPID != recordingPID, isOnScreen, layer == 0,
              bounds.width >= 16, bounds.height >= 16 else { return nil }
        let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.appName = app.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown App"
        self.title = name.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled Window"
        self.label = "\(self.appName) — \(self.title)"
    }

    init?(window: SCWindow, recordingPID: pid_t) {
        self.init(id: window.windowID, owningPID: window.owningApplication?.processID,
                  appName: window.owningApplication?.applicationName, title: window.title,
                  bounds: window.frame, isOnScreen: window.isOnScreen,
                  layer: window.windowLayer, recordingPID: recordingPID)
    }
}

enum RecordingSourceError: LocalizedError {
    case permission
    case mainDisplayUnavailable
    case windowUnavailable
    case regionUnavailable

    var errorDescription: String? {
        switch self {
        case .permission: "Allow screen recording in System Settings, then reopen Naveway."
        case .mainDisplayUnavailable: "The main display is unavailable."
        case .regionUnavailable: "The recording region is unavailable. Select a new region on the main display."
        case .windowUnavailable: "The selected window is unavailable. Bring it onscreen and refresh the list."
        }
    }
}

enum RecordingSourcePicker {
    static func windows() async throws -> [RecordingWindowOption] {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw RecordingSourceError.permission
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { RecordingWindowOption(window: $0, recordingPID: ownPID) }
            .sorted { $0.label == $1.label ? $0.id < $1.id : $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    static func previewMainDisplay() async throws -> (displayID: CGDirectDisplayID, image: CGImage) {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw RecordingSourceError.permission
        }
        let display = CGMainDisplayID()
        let source = try await filter(for: .mainDisplay)
        guard display == CGMainDisplayID() else { throw RecordingSourceError.mainDisplayUnavailable }
        let config = SCStreamConfiguration()
        let scale = min(1, 1_600 / CGFloat(source.width), 1_600 / CGFloat(source.height))
        config.width = max(2, Int(CGFloat(source.width) * scale))
        config.height = max(2, Int(CGFloat(source.height) * scale))
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: source.filter, configuration: config)
        return (display, image)
    }

    static func filter(for source: RecordingSource) async throws -> RecordingConfiguration {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let windowsOnly: Bool
        if case .window = source { windowsOnly = true } else { windowsOnly = false }
        let content = try await SCShareableContent.excludingDesktopWindows(windowsOnly, onScreenWindowsOnly: true)
        switch source {
        case .mainDisplay, .region:
            let main = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == main }) else {
                throw RecordingSourceError.mainDisplayUnavailable
            }
            let ownApps = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            if case let .region(displayID, rect) = source {
                guard main == displayID,
                      let geometry = RecordingRegionGeometry(normalized: rect, displaySize: filter.contentRect.size,
                                                             scale: CGFloat(filter.pointPixelScale)) else {
                    throw RecordingSourceError.regionUnavailable
                }
                return RecordingConfiguration(filter: filter, width: geometry.width, height: geometry.height,
                                              sourceRect: geometry.sourceRect)
            }
            return RecordingConfiguration(filter: filter, width: CGDisplayPixelsWide(main), height: CGDisplayPixelsHigh(main))
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  RecordingWindowOption(window: window, recordingPID: ownPID) != nil else {
                throw RecordingSourceError.windowUnavailable
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = filter.contentRect.size
            return RecordingConfiguration(filter: filter, width: max(2, Int(size.width * scale) / 2 * 2),
                                          height: max(2, Int(size.height * scale) / 2 * 2))
        }
    }
}
