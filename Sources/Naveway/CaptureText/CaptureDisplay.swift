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
        NSScreen.screens.compactMap { fromScreen($0) }
    }

    @MainActor static func fromScreen(_ screen: NSScreen) -> Self? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = number.uint32Value
        let permanentID = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? String(id)
        let frame = screen.frame, scale = screen.backingScaleFactor
        return Self(id: id, permanentID: permanentID, name: screen.localizedName, frame: frame,
                    pixels: CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded()))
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
    var pointPixelScale: CGFloat { CGFloat(filter.pointPixelScale) }

    init(display: CaptureDisplay, requiringAppExclusion: Bool = false) async throws {
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: !requiringAppExclusion)
        guard let chosen = content.displays.first(where: { $0.displayID == display.id }) else { throw DisplayCaptureError.removed }
        let ownApplications = content.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier
        }
        guard !requiringAppExclusion || !ownApplications.isEmpty else { throw DisplayCaptureError.noImage }
        let filter = SCContentFilter(display: chosen, excludingApplications: ownApplications, exceptingWindows: [])
        try self.init(display: display, filter: filter)
    }

    init(includingOnly group: WindowPickerGroup) async throws {
        let (filter, _) = try await CaptureWindowGroup.filter(for: group)
        try self.init(display: group.scope.display, filter: filter)
    }

    private init(display: CaptureDisplay, filter: SCContentFilter) throws {
        self.filter = filter
        let size = filter.contentRect.size, scale = CGFloat(filter.pointPixelScale)
        guard scale > 0, (size.width * scale).rounded() == display.pixels.width,
              (size.height * scale).rounded() == display.pixels.height else { throw DisplayCaptureError.changed }
        self.display = display
    }

    // ScreenCaptureKit can finish a pending read after the picker or scroll
    // session has been cancelled. Check both sides of the system call.
    static func captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        try Task.checkCancellation()
        let image = try await SCScreenshotManager.captureImage(contentFilter: contentFilter, configuration: configuration)
        try Task.checkCancellation()
        return image
    }

    func image(in rect: CGRect, preview: Bool = false, includesCursor: Bool = false) async throws -> CGImage {
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        let rect = try display.validated(rect)
        let size = filter.contentRect.size
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: rect.minX * size.width / display.pixels.width, y: rect.minY * size.height / display.pixels.height,
            width: rect.width * size.width / display.pixels.width, height: rect.height * size.height / display.pixels.height)
        let ratio = preview ? min(1, 1600 / max(rect.width, rect.height)) : 1
        config.width = max(1, Int((rect.width * ratio).rounded()))
        config.height = max(1, Int((rect.height * ratio).rounded()))
        config.showsCursor = includesCursor && !preview
        let image = try await Self.captureImage(contentFilter: filter, configuration: config)
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        return image
    }

    func chooseWindow(presenting parent: NSWindow?) async throws -> CaptureWindowIdentity? {
        let windows = try await eligibleWindows()
        guard !windows.isEmpty else { throw DisplayCaptureError.noWindows }
        guard let index = await chooseWindowIndex(labels: windows.map { $0.1.label }, presenting: parent) else { return nil }
        let chosen = windows[index].1
        return CaptureWindowIdentity(id: chosen.id, owner: chosen.ownerPID)
    }

    private func chooseWindowIndex(labels: [String], presenting parent: NSWindow?) async -> Int? {
        let prefs = NavewayPreferences.shared
        let picker = CaptureWindowList(titles: labels, title: String(format: prefs.text("Choose a window on %@"), display.name))
        return await picker.choose(presenting: parent)?.first
    }

    func chooseWindowForScroll(presenting parent: NSWindow?) async throws -> WindowScrollTarget? {
        switch try await chooseWindowByPoint() {
        case .window(let selection):
            try selection.validate()
            return try WindowScrollTarget(window: selection.window, owner: selection.owner, scope: selection.scope,
                                          displays: WindowScrollDisplay.connected())
        case .list:
            let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
            let options = try await eligibleWindows()
            let windows = CaptureWindowCandidate.visible()
            let displays = WindowScrollDisplay.connected()
            let choices = options.compactMap { _, option -> (target: WindowScrollTarget, label: String)? in
                let id = CaptureWindowIdentity(id: option.id, owner: option.ownerPID)
                guard let owner = WindowPickerOwner.current(id.owner), let candidate = windows.first(where: { $0.identity == id }),
                      let target = try? WindowScrollTarget(window: candidate, owner: owner, scope: scope, displays: displays) else { return nil }
                return (target, option.label)
            }
            guard !choices.isEmpty else { throw WindowScrollTarget.Failure.outsideDisplay }
            guard let index = await chooseWindowIndex(labels: choices.map(\.label), presenting: parent) else { return nil }
            let chosen = choices[index].target
            try chosen.validate()
            return chosen
        case .group, .region, .windowRegion, nil: return nil
        }
    }

    func chooseWindowByPoint(mode: DisplayWindowOverlay.Mode = .single,
                             pixels: CapturePixelInspector.Settings? = nil) async throws -> DisplayWindowOverlay.Choice? {
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        let windows = try await eligibleWindows()
        guard !windows.isEmpty else { throw DisplayCaptureError.noWindows }
        return try await DisplayWindowOverlay.select(in: scope, eligible: windowOwners(in: windows), mode: mode, pixels: pixels)
    }

    func chooseScreenshot(startingIn mode: DisplayWindowOverlay.ScreenshotMode, settings: CaptureRegionSettings,
                          outline: RegionSelectionOutline, pixels: CapturePixelInspector.Settings,
                          pin: ScreenshotPinRequest?) async throws -> DisplayWindowOverlay.Choice? {
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        let eligible = windowOwners(in: try await eligibleWindows())
        return try await DisplayWindowOverlay.selectScreenshot(in: scope, eligible: eligible, startingIn: mode,
                                                               settings: settings, outline: outline, pixels: pixels, pin: pin)
    }

    private func windowOwners(in windows: [(SCWindow, RecordingWindowOption)]) -> [CaptureWindowIdentity: WindowPickerOwner] {
        var eligible: [CaptureWindowIdentity: WindowPickerOwner] = [:]
        for (_, option) in windows {
            let id = CaptureWindowIdentity(id: option.id, owner: option.ownerPID)
            if let owner = WindowPickerOwner.current(id.owner) { eligible[id] = owner }
        }
        return eligible
    }

    func windowImage(_ selection: WindowPickerSelection, includesCursor: Bool = false) async throws -> (image: CGImage, scale: CGFloat) {
        guard selection.scope.display == display else { throw DisplayCaptureError.changed }
        return try await windowImage(selection.window.identity, includesCursor: includesCursor, validate: selection.validate)
    }

    func windowRegionImage(_ selection: WindowPickerSelection,
                           includesCursor: Bool = false) async throws -> (image: CGImage, bounds: CGRect) {
        guard selection.scope.display == display else { throw DisplayCaptureError.changed }
        return try await selection.captureVisibleRegion { rect in
            try await image(in: rect, includesCursor: includesCursor)
        }
    }

    func windowImage(_ identity: CaptureWindowIdentity, includesCursor: Bool = false,
                     validate: () throws -> Void = {}) async throws -> (image: CGImage, scale: CGFloat) {
        try validate()
        let windows = try await eligibleWindows()
        try validate()
        guard let window = windows.first(where: { $0.1.id == identity.id && $0.1.ownerPID == identity.owner })?.0 else {
            throw RecordingSourceError.windowUnavailable
        }
        let windowFilter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(windowFilter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((windowFilter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((windowFilter.contentRect.height * scale).rounded()))
        config.showsCursor = includesCursor
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        let image = try await Self.captureImage(contentFilter: windowFilter, configuration: config)
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        try validate()
        return (image, scale)
    }

    func eligibleWindows() async throws -> [(SCWindow, RecordingWindowOption)] {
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

@MainActor
final class CaptureWindowList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let alert: NSAlert
    let table: NSTableView
    private let capture: NSButton
    private let titles: [String]

    init(titles: [String], title: String, explanation: String = "", multiple: Bool = false, preselected: IndexSet = []) {
        self.titles = Set(titles).count == titles.count ? titles : titles.enumerated().map { "\($0.offset + 1). \($0.element)" }
        let size = CGSize(width: 440, height: CGFloat(min(280, max(34, titles.count * 27))))
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: size))
        scroll.hasVerticalScroller = true
        let table = NSTableView(frame: scroll.bounds)
        self.table = table
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("window"))
        column.width = size.width
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 25
        table.usesAlternatingRowBackgroundColors = true
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = multiple
        scroll.documentView = table

        let alert = NSAlert()
        self.alert = alert
        let prefs = NavewayPreferences.shared
        alert.messageText = title
        alert.informativeText = explanation
        alert.accessoryView = scroll
        capture = alert.addButton(withTitle: prefs.text("Capture"))
        alert.addButton(withTitle: prefs.text("Cancel")).keyEquivalent = "\u{1B}"
        super.init()
        table.setAccessibilityLabel(prefs.text("Window"))
        table.delegate = self
        table.dataSource = self
        table.reloadData()
        table.selectRowIndexes(IndexSet(preselected.filter(titles.indices.contains)), byExtendingSelection: false)
        if let first = table.selectedRowIndexes.first { table.scrollRowToVisible(first) }
        capture.isEnabled = !table.selectedRowIndexes.isEmpty
        alert.window.initialFirstResponder = table
    }

    func choose(presenting parent: NSWindow?) async -> IndexSet? {
        guard !Task.isCancelled else { return nil }
        let response: NSApplication.ModalResponse
        NSApp.activate()
        if let parent {
            parent.makeKeyAndOrderFront(nil)
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: parent) { continuation.resume(returning: $0) }
            }
        } else {
            response = alert.runModal()
        }
        let selected = IndexSet(table.selectedRowIndexes.filter(titles.indices.contains))
        guard !Task.isCancelled, response == .alertFirstButtonReturn, !selected.isEmpty else { return nil }
        return selected
    }


    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: titles[row])
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        capture.isEnabled = !table.selectedRowIndexes.isEmpty
    }
}
