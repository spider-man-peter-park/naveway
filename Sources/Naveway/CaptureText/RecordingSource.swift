import AppKit
import ScreenCaptureKit

enum RecordingSource: Equatable, Sendable {
    case mainDisplay
    case window(CGWindowID)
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

    var errorDescription: String? {
        switch self {
        case .permission: "Allow screen recording in System Settings, then reopen Naveway."
        case .mainDisplayUnavailable: "The main display is unavailable."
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

    static func filter(for source: RecordingSource) async throws -> (SCContentFilter, Int, Int) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(source != .mainDisplay, onScreenWindowsOnly: true)
        switch source {
        case .mainDisplay:
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                throw RecordingSourceError.mainDisplayUnavailable
            }
            let ownApps = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            return (filter, CGDisplayPixelsWide(display.displayID), CGDisplayPixelsHigh(display.displayID))
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  RecordingWindowOption(window: window, recordingPID: ownPID) != nil else {
                throw RecordingSourceError.windowUnavailable
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = filter.contentRect.size
            return (filter, max(2, Int(size.width * scale) / 2 * 2), max(2, Int(size.height * scale) / 2 * 2))
        }
    }
}
