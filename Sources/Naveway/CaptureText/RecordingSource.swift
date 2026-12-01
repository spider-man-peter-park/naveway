import AppKit
import ScreenCaptureKit

enum RecordingSource: Equatable, Sendable {
    case display(CaptureDisplay)
    case window(CGWindowID, owner: pid_t)
    case region(display: CaptureDisplay, rect: CGRect)
    case application(RecordingApplicationOption, on: CaptureDisplay)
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
    let ownerPID: pid_t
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
        self.ownerPID = owningPID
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

struct RecordingApplicationOption: Hashable, Identifiable, Sendable {
    struct Identity: Hashable, Sendable {
        let pid: pid_t
        let bundleID: String
        let launchDate: Date
    }

    let id: Identity
    let name: String

    init?(pid: pid_t, bundleID: String, launchDate: Date?, name: String, ownPID: pid_t,
          visibleWindows: [CGRect], on displayBounds: CGRect) {
        guard pid != ownPID, !bundleID.isEmpty, let launchDate,
              visibleWindows.contains(where: { !$0.intersection(displayBounds).isEmpty }) else { return nil }
        self.id = Identity(pid: pid, bundleID: bundleID, launchDate: launchDate)
        self.name = name.isEmpty ? bundleID : name
    }
}

enum RecordingSourceError: LocalizedError {
    case permission, windowUnavailable, regionUnavailable, appUnavailable, formatUnavailable

    var errorDescription: String? {
        switch self {
        case .permission: "Allow screen recording in System Settings, then reopen Naveway."
        case .regionUnavailable: "Select a new recording region on the chosen display."
        case .windowUnavailable: "The selected window is unavailable. Bring it onscreen and refresh the list."
        case .appUnavailable: "The selected application has no eligible windows on this display or has restarted. Refresh the list."
        case .formatUnavailable: "This macOS installation cannot record in the chosen file format."
        }
    }
}

@MainActor
enum RecordingSourcePicker {
    private static func content() async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw RecordingSourceError.permission
        }
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func windows() async throws -> [RecordingWindowOption] {
        let content = try await content()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { RecordingWindowOption(window: $0, recordingPID: ownPID) }
            .sorted { $0.label == $1.label ? $0.id < $1.id : $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private static func applications(in content: SCShareableContent, on display: CaptureDisplay)
        -> [(SCRunningApplication, RecordingApplicationOption)] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let windows = content.windows.filter { RecordingWindowOption(window: $0, recordingPID: ownPID) != nil }
        let byPID = Dictionary(grouping: windows, by: { $0.owningApplication?.processID })
        return content.applications.compactMap { app in
            let running = NSRunningApplication(processIdentifier: app.processID)
            guard let option = RecordingApplicationOption(pid: app.processID, bundleID: app.bundleIdentifier,
                launchDate: running?.launchDate, name: app.applicationName, ownPID: ownPID,
                visibleWindows: byPID[app.processID]?.map(\.frame) ?? [], on: CGDisplayBounds(display.id)) else { return nil }
            return (app, option)
        }
    }

    static func applications(on display: CaptureDisplay) async throws -> [RecordingApplicationOption] {
        let content = try await content()
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        return applications(in: content, on: display).map(\.1).sorted {
            $0.name == $1.name ? $0.id.pid < $1.id.pid : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func preview(on display: CaptureDisplay) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw RecordingSourceError.permission }
        let capture = try await PinnedDisplayCapture(display: display)
        return try await capture.image(in: display.fullRect, preview: true)
    }

    static func filter(for source: RecordingSource) async throws -> RecordingConfiguration {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let content = try await content()
        let target: CaptureDisplay
        switch source {
        case .window(let id, let owner):
            guard let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == owner }),
                  RecordingWindowOption(window: window, recordingPID: ownPID) != nil else { throw RecordingSourceError.windowUnavailable }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = filter.contentRect.size
            return RecordingConfiguration(filter: filter, width: max(2, Int(size.width * scale) / 2 * 2),
                                          height: max(2, Int(size.height * scale) / 2 * 2))
        case .display(let display), .region(let display, _), .application(_, let display): target = display
        }
        _ = try target.requireConnected(in: CaptureDisplay.connected())
        guard let display = content.displays.first(where: { $0.displayID == target.id }) else { throw DisplayCaptureError.removed }
        let filter: SCContentFilter
        if case let .application(selected, _) = source {
            guard let (app, _) = applications(in: content, on: target).first(where: { $0.1.id == selected.id }) else {
                throw RecordingSourceError.appUnavailable
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == ownPID }, exceptingWindows: [])
        }
        let rect = filter.contentRect.size, scale = CGFloat(filter.pointPixelScale)
        guard (rect.width * scale).rounded() == target.pixels.width,
              (rect.height * scale).rounded() == target.pixels.height else { throw DisplayCaptureError.changed }
        if case let .region(_, normalized) = source {
            guard let geometry = RecordingRegionGeometry(normalized: normalized, displaySize: rect, scale: scale) else {
                throw RecordingSourceError.regionUnavailable
            }
            return RecordingConfiguration(filter: filter, width: geometry.width, height: geometry.height, sourceRect: geometry.sourceRect)
        }
        return RecordingConfiguration(filter: filter, width: Int(target.pixels.width) / 2 * 2,
                                      height: Int(target.pixels.height) / 2 * 2)
    }
}
