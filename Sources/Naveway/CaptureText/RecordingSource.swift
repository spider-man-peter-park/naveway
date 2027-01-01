import AppKit
import ScreenCaptureKit

enum RecordingSourceMode: String, CaseIterable, Identifiable, Sendable {
    case display = "Display"
    case application = "Application"
    case window = "Window"
    case region = "Region"

    var id: Self { self }
}

enum RecordingSource: Equatable, Sendable {
    case display(CaptureDisplay)
    case window(CGWindowID, owner: pid_t, instance: WindowPickerOwner? = nil)
    case region(display: CaptureDisplay, rect: CGRect)
    case application(RecordingApplicationOption, on: CaptureDisplay)
}

struct RecordingResumeTarget {
    let source: RecordingSource
    private let owner: WindowPickerOwner?

    init(_ source: RecordingSource, lookup: (pid_t) -> WindowPickerOwner? = WindowPickerOwner.current) {
        self.source = source
        if case .window(_, let pid, let instance) = source { owner = instance ?? lookup(pid) }
        else { owner = nil }
    }

    func verifyOwner(lookup: (pid_t) -> WindowPickerOwner? = WindowPickerOwner.current) throws {
        if case .window(_, let pid, _) = source {
            guard let owner, owner == lookup(pid) else { throw RecordingSourceError.windowUnavailable }
        }
    }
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
        // Normalizing a window and adding its extent can put an integer edge a few
        // floating-point steps below the original pixel. Preserve real subpixel crops.
        func edge(_ coordinate: CGFloat) -> CGFloat {
            let nearest = coordinate.rounded()
            return abs(nearest - coordinate) <= 4 * coordinate.ulp ? nearest : coordinate.rounded(.down)
        }
        let x = edge(selection.minX * pixelWidth)
        let y = edge(selection.minY * pixelHeight)
        width = Int(edge(selection.maxX * pixelWidth) - x) / 2 * 2
        height = Int(edge(selection.maxY * pixelHeight) - y) / 2 * 2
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
    var controlsLocation: RecordingControlsLocation? = nil
}

struct RecordingWindowOption: Identifiable, Equatable {
    let id: CGWindowID
    let ownerPID: pid_t
    let bounds: CGRect
    var instance: WindowPickerOwner?
    var identity: CaptureWindowIdentity { .init(id: id, owner: ownerPID) }
    private let appName: String?
    private let title: String?

    @MainActor var label: String { label(localizing: NavewayPreferences.shared.text) }

    func label(localizing text: (String) -> String) -> String {
        let app = appName ?? text("Unknown App")
        let window = title ?? text("Untitled Window")
        return "\(app) — \(window)"
    }

    init?(id: CGWindowID, owningPID: pid_t?, appName: String?, title: String?, bounds: CGRect,
          isOnScreen: Bool, layer: Int, recordingPID: pid_t) {
        guard let owningPID, owningPID != recordingPID, isOnScreen, layer == 0,
              bounds.width >= 16, bounds.height >= 16 else { return nil }
        let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.ownerPID = owningPID
        self.bounds = bounds
        self.appName = app.flatMap { $0.isEmpty ? nil : $0 }
        self.title = name.flatMap { $0.isEmpty ? nil : $0 }
    }

    init?(window: SCWindow, recordingPID: pid_t) {
        self.init(id: window.windowID, owningPID: window.owningApplication?.processID,
                  appName: window.owningApplication?.applicationName, title: window.title,
                  bounds: window.frame, isOnScreen: window.isOnScreen,
                  layer: window.windowLayer, recordingPID: recordingPID)
    }
}

struct RecordingWindowChoice: Equatable, Sendable {
    let identity: CaptureWindowIdentity
    let owner: WindowPickerOwner

    func select(in windows: [RecordingWindowOption]) throws -> RecordingWindowSelection {
        guard windows.contains(where: { $0.identity == identity && $0.instance == owner }) else {
            throw RecordingSourceError.windowUnavailable
        }
        var selection = RecordingWindowSelection()
        selection.replace(with: windows)
        selection.selected = identity
        return selection
    }

    func recordingRegion(in windows: [RecordingWindowOption], on scope: WindowPickerScope) throws -> CGRect {
        guard let window = windows.first(where: { $0.identity == identity && $0.instance == owner }) else {
            throw RecordingSourceError.windowUnavailable
        }
        let screen = scope.screenBounds
        let frame = window.bounds
        guard [screen.minX, screen.minY, screen.width, screen.height, frame.minX, frame.minY, frame.width, frame.height]
            .allSatisfy(\.isFinite), screen.width > 0, screen.height > 0 else { throw RecordingSourceError.regionUnavailable }
        let clipped = screen.intersection(frame)
        guard !clipped.isNull, !clipped.isEmpty else { throw RecordingSourceError.regionUnavailable }
        let rect = CGRect(x: (clipped.minX - screen.minX) / screen.width,
                          y: (clipped.minY - screen.minY) / screen.height,
                          width: clipped.width / screen.width, height: clipped.height / screen.height)
        guard RecordingRegionGeometry(normalized: rect, displaySize: scope.display.pixels, scale: 1) != nil else {
            throw RecordingSourceError.regionUnavailable
        }
        return rect
    }

    func application(in apps: [RecordingApplicationOption]) throws -> RecordingApplicationOption.Identity {
        guard let app = apps.first(where: {
            $0.id.pid == identity.owner && $0.id.bundleID == owner.bundle && $0.id.launchDate == owner.launch
        }) else { throw RecordingSourceError.appUnavailable }
        return app.id
    }
}

struct RecordingWindowSelection {
    private(set) var options: [RecordingWindowOption] = []
    var selected: CaptureWindowIdentity?

    var source: RecordingSource? {
        guard let selected, let option = options.first(where: { $0.identity == selected }) else { return nil }
        return .window(selected.id, owner: selected.owner, instance: option.instance)
    }

    mutating func replace(with options: [RecordingWindowOption]) {
        let previous = self.options.first { $0.identity == selected }
        self.options = options
        if !options.contains(where: { $0.identity == selected && $0.instance == previous?.instance }) { selected = nil }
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
    case permission, microphoneDenied, windowUnavailable, regionUnavailable, appUnavailable, formatUnavailable

    var errorDescription: String? {
        switch self {
        case .permission: "Allow screen recording in System Settings, then reopen Naveway."
        case .microphoneDenied: "Allow microphone access in System Settings to record your microphone."
        case .regionUnavailable: "Select a new recording region on the chosen display."
        case .windowUnavailable: "The selected window is unavailable. Bring it onscreen and refresh the list."
        case .appUnavailable: "The selected application has no eligible windows on this display or has restarted. Refresh the list."
        case .formatUnavailable: "This macOS installation cannot record in the chosen file format."
        }
    }
}

@MainActor
struct RecordingTargetPicker {
    var windows: () async throws -> [RecordingWindowOption] = RecordingSourcePicker.windows
    var applications: (CaptureDisplay) async throws -> [RecordingApplicationOption] = RecordingSourcePicker.applications(on:)
    var pick: (CaptureDisplay?) async throws -> RecordingWindowChoice? = ScreenCapture.pickRecordingWindow(on:)
    var preview: (CaptureDisplay) async throws -> CGImage = RecordingSourcePicker.preview(on:)

    func windowRegion(on scope: WindowPickerScope, validate: () throws -> Void) async throws -> RecordingRegionPreview? {
        guard let choice = try await pick(scope.display) else { return nil }
        try validate()
        let rect = try choice.recordingRegion(in: await windows(), on: scope)
        try validate()
        let image = try await preview(scope.display)
        try validate()
        let current = try choice.recordingRegion(in: await windows(), on: scope)
        try validate()
        guard rect == current else { throw RecordingSourceError.regionUnavailable }
        return RecordingRegionPreview(display: scope.display, image: image, initialRegion: rect)
    }
}

@MainActor
enum RecordingSourcePicker {
    private static func content() async throws -> SCShareableContent {
        guard NavewayPermission.hasScreenCaptureAccess() else {
            throw RecordingSourceError.permission
        }
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func windows() async throws -> [RecordingWindowOption] {
        let content = try await content()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { window -> RecordingWindowOption? in
            guard var option = RecordingWindowOption(window: window, recordingPID: ownPID),
                  let instance = WindowPickerOwner.current(option.ownerPID) else { return nil }
            option.instance = instance
            return option
        }.sorted { $0.label == $1.label ? $0.id < $1.id : $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private static func applications(in content: SCShareableContent, on display: CaptureDisplay)
        -> [(SCRunningApplication, RecordingApplicationOption)] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let windows = content.windows.filter { RecordingWindowOption(window: $0, recordingPID: ownPID) != nil }
        let byPID = Dictionary(grouping: windows, by: { $0.owningApplication?.processID })
        return content.applications.compactMap { app in
            guard let owner = WindowPickerOwner.current(app.processID), owner.bundle == app.bundleIdentifier,
                  let option = RecordingApplicationOption(pid: app.processID, bundleID: app.bundleIdentifier,
                launchDate: owner.launch, name: app.applicationName, ownPID: ownPID,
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
        guard NavewayPermission.hasScreenCaptureAccess() else { throw RecordingSourceError.permission }
        let capture = try await PinnedDisplayCapture(display: display)
        return try await capture.image(in: display.fullRect, preview: true)
    }

    static func filter(for source: RecordingSource) async throws -> RecordingConfiguration {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let content = try await content()
        let target: CaptureDisplay
        switch source {
        case .window(let id, let owner, let instance):
            guard let instance, WindowPickerOwner.current(owner) == instance,
                  let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == owner }),
                  RecordingWindowOption(window: window, recordingPID: ownPID) != nil else { throw RecordingSourceError.windowUnavailable }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let size = filter.contentRect.size
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            let controlDisplay = content.displays.first { CGDisplayBounds($0.displayID).contains(center) }
            return RecordingConfiguration(filter: filter, width: max(2, Int(size.width * scale) / 2 * 2),
                                          height: max(2, Int(size.height * scale) / 2 * 2),
                                          controlsLocation: .init(displayID: controlDisplay?.displayID ?? CGMainDisplayID()))
        case .display(let display), .region(let display, _), .application(_, let display): target = display
        }
        _ = try target.requireConnected(in: CaptureDisplay.connected())
        guard let display = content.displays.first(where: { $0.displayID == target.id }) else { throw DisplayCaptureError.removed }
        let filter: SCContentFilter
        var controlsLocation: RecordingControlsLocation?
        if case let .application(selected, _) = source {
            guard let (app, _) = applications(in: content, on: target).first(where: { $0.1.id == selected.id }) else {
                throw RecordingSourceError.appUnavailable
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            controlsLocation = .init(displayID: target.id)
        } else {
            let ownApplications = content.applications.filter { $0.processID == ownPID }
            filter = SCContentFilter(display: display, excludingApplications: ownApplications, exceptingWindows: [])
            if !ownApplications.isEmpty { controlsLocation = .init(displayID: target.id) }
        }
        let rect = filter.contentRect.size, scale = CGFloat(filter.pointPixelScale)
        guard (rect.width * scale).rounded() == target.pixels.width,
              (rect.height * scale).rounded() == target.pixels.height else { throw DisplayCaptureError.changed }
        if case let .region(_, normalized) = source {
            guard let geometry = RecordingRegionGeometry(normalized: normalized, displaySize: rect, scale: scale) else {
                throw RecordingSourceError.regionUnavailable
            }
            controlsLocation?.region = CGRect(x: geometry.sourceRect.minX / rect.width, y: geometry.sourceRect.minY / rect.height,
                                              width: geometry.sourceRect.width / rect.width, height: geometry.sourceRect.height / rect.height)
            return RecordingConfiguration(filter: filter, width: geometry.width, height: geometry.height,
                                          sourceRect: geometry.sourceRect, controlsLocation: controlsLocation)
        }
        return RecordingConfiguration(filter: filter, width: Int(target.pixels.width) / 2 * 2,
                                      height: Int(target.pixels.height) / 2 * 2, controlsLocation: controlsLocation)
    }
}
