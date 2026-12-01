import AppKit
import ScreenCaptureKit

struct CaptureWindowIdentity: Hashable {
    let id: CGWindowID
    let owner: pid_t
}

enum CaptureWindowGroup {
    static func sourceRect(for frames: [CGRect], on display: CGRect) throws -> CGRect {
        guard !display.isEmpty, !frames.isEmpty else { throw RecordingSourceError.windowUnavailable }
        var union = CGRect.null
        for frame in frames {
            let intersection = display.intersection(frame)
            guard !intersection.isNull, !intersection.isEmpty else { throw RecordingSourceError.windowUnavailable }
            union = union.union(intersection)
        }
        return union.offsetBy(dx: -display.minX, dy: -display.minY)
    }
}

extension PinnedDisplayCapture {
    func chooseWindowGroup() async throws -> [CaptureWindowIdentity]? {
        let options = try await eligibleWindows()
        guard !options.isEmpty else { throw DisplayCaptureError.noWindows }
        let buttons = options.map { NSButton(checkboxWithTitle: $0.1.label, target: nil, action: nil) }
        let stack = NSStackView(views: buttons)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setFrameSize(NSSize(width: 450, height: max(34, stack.fittingSize.height)))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 450, height: min(280, stack.frame.height)))
        scroll.hasVerticalScroller = true
        scroll.documentView = stack
        let alert = NSAlert()
        alert.messageText = "Capture windows on \(display.name)"
        alert.informativeText = "Select the windows to keep together in one image."
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Capture")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let selected = options.enumerated().compactMap { index, pair -> CaptureWindowIdentity? in
            guard buttons[index].state == .on, let owner = pair.0.owningApplication?.processID else { return nil }
            return .init(id: pair.1.id, owner: owner)
        }
        guard !selected.isEmpty else { throw DisplayCaptureError.noWindows }
        return selected
    }

    func groupedImage(_ selected: [CaptureWindowIdentity]) async throws -> CGImage {
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let screen = shareable.displays.first(where: { $0.displayID == display.id }) else { throw DisplayCaptureError.removed }
        let ids = Set(selected)
        let windows = shareable.windows.filter { window in
            guard let owner = window.owningApplication?.processID else { return false }
            return ids.contains(.init(id: window.windowID, owner: owner))
        }
        guard windows.count == ids.count else { throw RecordingSourceError.windowUnavailable }
        let source = try CaptureWindowGroup.sourceRect(for: windows.map(\.frame), on: screen.frame)
        let filter = SCContentFilter(display: screen, including: windows)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.sourceRect = source
        config.width = max(1, Int((source.width * scale).rounded()))
        config.height = max(1, Int((source.height * scale).rounded()))
        try ScrollStitch.validateFrame(width: config.width, height: config.height)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        return image
    }
}
