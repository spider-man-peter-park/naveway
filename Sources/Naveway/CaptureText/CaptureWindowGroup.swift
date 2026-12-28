import AppKit
import ScreenCaptureKit

struct CaptureWindowIdentity: Hashable {
    let id: CGWindowID
    let owner: pid_t
}

enum CaptureWindowGroup {
    static func sourceRect(for frames: [CGRect], on display: CGRect) throws -> CGRect {
        guard !display.isEmpty, !display.isInfinite, !frames.isEmpty else { throw RecordingSourceError.windowUnavailable }
        var union = CGRect.null
        for frame in frames {
            let intersection = display.intersection(frame)
            guard !intersection.isEmpty, !intersection.isInfinite else { throw RecordingSourceError.windowUnavailable }
            union = union.union(intersection)
        }
        return union.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    @MainActor static func filter(for group: WindowPickerGroup) async throws -> (SCContentFilter, CGRect) {
        let display = group.scope.display
        try Task.checkCancellation()
        try group.validate()
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try group.validate()
        guard let screen = shareable.displays.first(where: { $0.displayID == display.id }) else { throw DisplayCaptureError.removed }
        let ids = Set(group.identities)
        let windows = shareable.windows.filter { window in
            guard let owner = window.owningApplication?.processID else { return false }
            return ids.contains(.init(id: window.windowID, owner: owner))
        }
        guard windows.count == ids.count else { throw RecordingSourceError.windowUnavailable }
        let source = try CaptureWindowGroup.sourceRect(for: windows.map(\.frame), on: screen.frame)
        let filter = SCContentFilter(display: screen, including: windows)
        return (filter, source)
    }

    static func configuration(source: CGRect, scale: CGFloat, display: CaptureDisplay,
                              includesCursor: Bool) throws -> SCStreamConfiguration {
        let width = (source.width * scale).rounded()
        let height = (source.height * scale).rounded()
        guard scale > 0, scale.isFinite, source.width > 0, source.height > 0, width.isFinite, height.isFinite,
              width <= display.pixels.width, height <= display.pixels.height,
              let rasterWidth = Int(exactly: max(1, width)), let rasterHeight = Int(exactly: max(1, height)) else {
            throw DisplayCaptureError.changed
        }
        try ScrollStitch.validateFrame(width: rasterWidth, height: rasterHeight)
        let config = SCStreamConfiguration()
        config.sourceRect = source
        config.width = rasterWidth
        config.height = rasterHeight
        config.showsCursor = includesCursor
        config.ignoreShadowsDisplay = true
        config.shouldBeOpaque = false
        return config
    }
}

extension PinnedDisplayCapture {
    func chooseWindowGroup(presenting parent: NSWindow?, preselect: WindowPickerGroup? = nil) async throws -> WindowPickerGroup? {
        let windows = try await eligibleWindows()
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        let visible = Dictionary(CaptureWindowCandidate.visible().map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = windows.compactMap { _, option -> (label: String, member: WindowPickerGroup.Member)? in
            let identity = CaptureWindowIdentity(id: option.id, owner: option.ownerPID)
            guard let window = visible[identity], window.isNormal, scope.outline(for: window.frame) != nil,
                  let owner = WindowPickerOwner.current(identity.owner) else { return nil }
            return (option.label, .init(window: window, owner: owner))
        }
        guard !rows.isEmpty else { throw DisplayCaptureError.noWindows }
        let oldOwners = Dictionary((preselect?.selections ?? []).map { ($0.window.identity, $0.owner) },
                                   uniquingKeysWith: { first, _ in first })
        let checked = IndexSet(rows.indices.filter { index in
            let member = rows[index].member
            return oldOwners[member.window.identity] == member.owner
        })
        let prefs = NavewayPreferences.shared
        let picker = CaptureWindowList(titles: rows.map(\.label), title: String(format: prefs.text("Capture windows on %@"), display.name),
                                      explanation: prefs.text("Command-click a row to add or remove a window."),
                                      multiple: true, preselected: checked)
        guard let selection = await picker.choose(presenting: parent) else { return nil }
        let group = WindowPickerGroup(scope: scope, selections: selection.map { rows[$0].member })
        try group.validate()
        return group
    }

    func groupedImage(_ group: WindowPickerGroup, includesCursor: Bool = false) async throws -> (image: CGImage, scale: CGFloat) {
        guard group.scope.display == display else { throw DisplayCaptureError.changed }
        let (filter, source) = try await CaptureWindowGroup.filter(for: group)
        let scale = CGFloat(filter.pointPixelScale)
        guard scale == pointPixelScale else { throw DisplayCaptureError.changed }
        let config = try CaptureWindowGroup.configuration(source: source, scale: scale, display: display, includesCursor: includesCursor)
        try Task.checkCancellation()
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try group.validate()
        try Task.checkCancellation()
        guard image.width == config.width, image.height == config.height else { throw DisplayCaptureError.changed }
        return (image, scale)
    }
}
