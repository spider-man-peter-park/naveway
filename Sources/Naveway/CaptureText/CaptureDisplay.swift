import AppKit
import ScreenCaptureKit

enum DisplayCaptureError: LocalizedError {
    case removed, changed, selection, noPrevious, noWindows, noImage
    var errorDescription: String? {
        switch self {
        case .removed: "The selected display disconnected. Choose a connected display."
        case .changed: "The selected display changed resolution or scale. Start a new capture."
        case .selection: "The region must fit inside the selected display."
        case .noPrevious: "No previous region matches this display and resolution."
        case .noWindows: "No eligible windows are visible on this display."
        case .noImage: "The selected display produced no image."
        }
    }
}

struct CaptureDisplay: Identifiable, Equatable, Codable, Sendable {
    let id: CGDirectDisplayID
    let permanentID: String
    let name: String
    let frame: CGRect // AppKit global points, bottom-left origin.
    let pixels: CGSize // Capture raster, top-left origin.
    var fullRect: CGRect { CGRect(origin: .zero, size: pixels) }

    @MainActor static func connected() -> [Self] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            let permanentID = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? String(id)
            return Self(id: id, permanentID: permanentID, name: screen.localizedName, frame: screen.frame,
                        pixels: CGSize(width: (screen.frame.width * screen.backingScaleFactor).rounded(),
                                       height: (screen.frame.height * screen.backingScaleFactor).rounded()))
        }
    }

    func requireConnected(in displays: [Self]) throws -> Self {
        guard let match = displays.first(where: { $0.id == id && $0.permanentID == permanentID }) else {
            throw DisplayCaptureError.removed
        }
        guard match.frame.size == frame.size, match.pixels == pixels else { throw DisplayCaptureError.changed }
        return match
    }

    // Convert from this display's local, flipped AppKit points; no global origin is added to SCK sourceRect.
    func localPixels(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max((point.x * pixels.width / frame.width).rounded(), 0), pixels.width),
                y: min(max((point.y * pixels.height / frame.height).rounded(), 0), pixels.height))
    }

    func localPoint(atGlobalPoint point: CGPoint, currentFrame: CGRect? = nil) -> CGPoint {
        let screen = currentFrame ?? frame
        return CGPoint(x: point.x - screen.minX, y: screen.maxY - point.y)
    }

    func pixels(atGlobalPoint point: CGPoint) -> CGPoint { localPixels(localPoint(atGlobalPoint: point)) }

    func points(_ pixelRect: CGRect) -> CGRect {
        CGRect(x: pixelRect.minX * frame.width / pixels.width, y: pixelRect.minY * frame.height / pixels.height,
               width: pixelRect.width * frame.width / pixels.width, height: pixelRect.height * frame.height / pixels.height)
    }

    func drag(from start: CGPoint, to end: CGPoint) -> CGRect {
        let a = localPixels(start), b = localPixels(end)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    func fixed(at cursor: CGPoint, width: Int, height: Int) throws -> CGRect {
        guard width > 0, height > 0, CGFloat(width) <= pixels.width, CGFloat(height) <= pixels.height else {
            throw DisplayCaptureError.selection
        }
        let point = localPixels(cursor)
        return CGRect(x: min(point.x, pixels.width - CGFloat(width)), y: min(point.y, pixels.height - CGFloat(height)),
                      width: CGFloat(width), height: CGFloat(height))
    }

    func normalizedRegion(_ region: CGRect) throws -> CGRect {
        guard region.width > 0, region.height > 0, [region.minX, region.minY, region.maxX, region.maxY].allSatisfy(\.isFinite),
              region.minX >= 0, region.minY >= 0, region.maxX <= 1.000001, region.maxY <= 1.000001 else {
            throw DisplayCaptureError.selection
        }
        let start = CGPoint(x: region.minX * frame.width, y: region.minY * frame.height)
        let end = CGPoint(x: region.maxX * frame.width, y: region.maxY * frame.height)
        return try validated(drag(from: start, to: end))
    }

    func validated(_ rect: CGRect) throws -> CGRect {
        guard rect.width >= 1, rect.height >= 1, fullRect.contains(rect), rect.integral == rect else {
            throw DisplayCaptureError.selection
        }
        return rect
    }
}

struct SavedCaptureRegion: Codable, Sendable {
    let displayKey: String
    let pixels: CGSize
    let bounds: CGRect

    init(display: CaptureDisplay, bounds: CGRect) {
        displayKey = display.permanentID; pixels = display.pixels; self.bounds = bounds
    }

    func restore(on display: CaptureDisplay) throws -> CGRect {
        guard display.permanentID == displayKey, display.pixels == pixels else { throw DisplayCaptureError.noPrevious }
        return try display.validated(bounds)
    }
}

@MainActor
struct PinnedDisplayCapture {
    let display: CaptureDisplay
    private let filter: SCContentFilter

    init(display: CaptureDisplay) async throws {
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let chosen = content.displays.first(where: { $0.displayID == display.id }) else { throw DisplayCaptureError.removed }
        filter = SCContentFilter(display: chosen, excludingApplications: content.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier
        }, exceptingWindows: [])
        let size = filter.contentRect.size, scale = CGFloat(filter.pointPixelScale)
        guard scale > 0, (size.width * scale).rounded() == display.pixels.width,
              (size.height * scale).rounded() == display.pixels.height else { throw DisplayCaptureError.changed }
        self.display = display
    }

    func image(in rect: CGRect, preview: Bool = false) async throws -> CGImage {
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        let rect = try display.validated(rect)
        let size = filter.contentRect.size
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: rect.minX * size.width / display.pixels.width, y: rect.minY * size.height / display.pixels.height,
            width: rect.width * size.width / display.pixels.width, height: rect.height * size.height / display.pixels.height)
        let ratio = preview ? min(1, 1600 / max(rect.width, rect.height)) : 1
        config.width = max(1, Int((rect.width * ratio).rounded()))
        config.height = max(1, Int((rect.height * ratio).rounded()))
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        return image
    }

    func chooseWindow() async throws -> CGWindowID? {
        let windows = try await eligibleWindows()
        guard !windows.isEmpty else { throw DisplayCaptureError.noWindows }
        let picker = NSPopUpButton()
        picker.addItems(withTitles: windows.map { $0.1.label })
        let alert = NSAlert()
        alert.messageText = "Choose a window on \(display.name)"
        alert.accessoryView = picker
        alert.addButton(withTitle: "Capture")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, windows.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return windows[picker.indexOfSelectedItem].1.id
    }

    func windowImage(_ id: CGWindowID) async throws -> CGImage {
        let windows = try await eligibleWindows()
        guard let window = windows.first(where: { $0.1.id == id })?.0 else { throw RecordingSourceError.windowUnavailable }
        let windowFilter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((windowFilter.contentRect.width * CGFloat(windowFilter.pointPixelScale)).rounded()))
        config.height = max(1, Int((windowFilter.contentRect.height * CGFloat(windowFilter.pointPixelScale)).rounded()))
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: windowFilter, configuration: config)
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        return image
    }

    private func eligibleWindows() async throws -> [(SCWindow, RecordingWindowOption)] {
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let screen = content.displays.first(where: { $0.displayID == display.id }) else { throw DisplayCaptureError.removed }
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { window -> (SCWindow, RecordingWindowOption)? in
            guard screen.frame.intersects(window.frame), let option = RecordingWindowOption(window: window, recordingPID: pid) else { return nil }
            return (window, option)
        }.sorted { $0.1.label.localizedStandardCompare($1.1.label) == .orderedAscending }
    }
}
