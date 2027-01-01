import AppKit

struct WindowPickerScope: Equatable {
    let display: CaptureDisplay
    let screenBounds: CGRect

    func globalPoint(from point: CGPoint) -> CGPoint {
        CGPoint(x: screenBounds.minX + point.x * screenBounds.width / display.frame.width,
                y: screenBounds.minY + point.y * screenBounds.height / display.frame.height)
    }

    func outline(for frame: CGRect) -> CGRect? {
        let clipped = frame.intersection(screenBounds)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        let xScale = display.frame.width / screenBounds.width, yScale = display.frame.height / screenBounds.height
        return CGRect(x: (clipped.minX - screenBounds.minX) * xScale, y: (clipped.minY - screenBounds.minY) * yScale,
                      width: clipped.width * xScale, height: clipped.height * yScale)
    }

    @MainActor func validate() throws {
        let current = try display.requireConnected(in: CaptureDisplay.connected())
        guard current.frame == display.frame, CGDisplayBounds(display.id) == screenBounds else { throw DisplayCaptureError.changed }
    }
}

struct WindowPickerOwner: Equatable {
    let launch: Date
    let bundle: String?

    static func current(_ pid: pid_t) -> Self? {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let launch = launchDate(pid: pid, reported: app.launchDate), !app.isTerminated else { return nil }
        return Self(launch: launch, bundle: app.bundleIdentifier)
    }

    static func launchDate(pid: pid_t, reported: Date?) -> Date? {
        // AppKit can omit the launch date for GUI programs started from a shell.
        if let reported { return reported }
        guard let instance = LocalProcessIdentity.read(pid, user: getuid()) else { return nil }
        return Date(timeIntervalSince1970: Double(instance.startedAt) / 1_000_000)
    }
}

struct WindowPickerSelection: Equatable {
    let window: CaptureWindowCandidate
    let owner: WindowPickerOwner
    let scope: WindowPickerScope
    let point: CGPoint
    let overlay: CaptureWindowIdentity

    static func hit(at point: CGPoint, ignoring overlay: CaptureWindowIdentity, in windows: [CaptureWindowCandidate],
                    eligible: [CaptureWindowIdentity: WindowPickerOwner], scope: WindowPickerScope) -> Self? {
        guard scope.screenBounds.contains(point),
              let top = topWindow(at: point, ignoring: overlay, in: windows),
              top.isNormal, let owner = eligible[top.identity] else { return nil }
        return Self(window: top, owner: owner, scope: scope, point: point, overlay: overlay)
    }

    static func confirm(_ shown: Self?, current: Self?, pressed: Self? = nil, requiresPress: Bool = false) -> Self? {
        guard let shown, let current, shown.matches(current), !requiresPress || pressed?.matches(current) == true else { return nil }
        return current
    }

    func isCurrent(owner: WindowPickerOwner?, windows: [CaptureWindowCandidate]) -> Bool {
        owner == self.owner && Self.topWindow(at: point, ignoring: overlay, in: windows) == window
    }

    func visibleRegion() throws -> CGRect {
        guard let bounds = scope.outline(for: window.frame) else { throw DisplayCaptureError.selection }
        let limit = CGPoint(x: bounds.maxX, y: bounds.maxY)
        return try scope.display.validated(scope.display.drag(from: bounds.origin, to: limit))
    }

    @MainActor
    func captureVisibleRegion(verify: (() throws -> Void)? = nil,
                              capture: (CGRect) async throws -> CGImage) async throws -> (image: CGImage, bounds: CGRect) {
        let verifySelection = verify ?? validate
        try Task.checkCancellation()
        try verifySelection()
        let bounds = try visibleRegion()
        let image = try await capture(bounds)
        try Task.checkCancellation()
        try verifySelection()
        guard image.width == Int(bounds.width), image.height == Int(bounds.height) else { throw DisplayCaptureError.changed }
        return (image, bounds)
    }

    private func matches(_ other: Self) -> Bool {
        window == other.window && owner == other.owner && scope == other.scope && overlay == other.overlay
    }

    private static func topWindow(at point: CGPoint, ignoring overlay: CaptureWindowIdentity,
                                  in windows: [CaptureWindowCandidate]) -> CaptureWindowCandidate? {
        windows.first { $0.identity != overlay && $0.frame.contains(point) }
    }

    @MainActor func validate() throws {
        try scope.validate()
        guard isCurrent(owner: WindowPickerOwner.current(window.identity.owner), windows: CaptureWindowCandidate.visible()) else {
            throw RecordingSourceError.windowUnavailable
        }
    }
}

struct WindowPickerGroup: Equatable {
    struct Member: Equatable {
        let window: CaptureWindowCandidate
        let owner: WindowPickerOwner
    }

    let scope: WindowPickerScope
    private(set) var selections: [Member]

    init(scope: WindowPickerScope, selections: [Member] = []) {
        self.scope = scope
        self.selections = selections
    }

    var identities: [CaptureWindowIdentity] { selections.map(\.window.identity) }

    mutating func toggle(_ selection: WindowPickerSelection) {
        guard selection.scope == scope else { return }
        if let index = selections.firstIndex(where: { $0.window.identity == selection.window.identity }) {
            selections.remove(at: index)
        } else {
            selections.append(Member(window: selection.window, owner: selection.owner))
        }
    }

    mutating func removeChangedWindows(in windows: [CaptureWindowCandidate]) -> Bool {
        let count = selections.count
        selections.removeAll { !windows.contains($0.window) }
        return selections.count != count
    }

    func isCurrent(in windows: [CaptureWindowCandidate], owner: (pid_t) -> WindowPickerOwner?) -> Bool {
        !selections.isEmpty && selections.allSatisfy { selection in
            windows.contains(selection.window) && owner(selection.window.identity.owner) == selection.owner
        }
    }

    @MainActor func validate() throws {
        try scope.validate()
        guard isCurrent(in: CaptureWindowCandidate.visible(), owner: WindowPickerOwner.current) else {
            throw RecordingSourceError.windowUnavailable
        }
    }
}

@MainActor
enum DisplayWindowOverlay {
    enum ScreenshotMode {
        case region, window, windows
    }

    enum Mode: Equatable {
        case single, screenshot, multiple, regionOrWindow
        case region(CaptureRegionSettings, RegionSelectionOutline)

        var supportsGroups: Bool { self == .screenshot || self == .multiple }
        var tracksAcrossDisplays: Bool { self == .single || self == .regionOrWindow }

        var usesNonactivatingPanels: Bool {
            switch self {
            case .regionOrWindow, .region: true
            default: false
            }
        }
    }
    enum Choice: Equatable {
        case window(WindowPickerSelection), windowRegion(WindowPickerSelection)
        case group(WindowPickerGroup), list(WindowPickerGroup?)
        case region(scope: WindowPickerScope, pixels: CGRect)
    }

    static func select(in scope: WindowPickerScope, eligible: [CaptureWindowIdentity: WindowPickerOwner], mode: Mode,
                       pixels: CapturePixelInspector.Settings? = nil) async throws -> Choice? {
        try await select(in: [scope], eligible: eligible, mode: mode, pixels: pixels)
    }

    static func selectRegionOrWindow(in scopes: [WindowPickerScope],
                                     eligible: [CaptureWindowIdentity: WindowPickerOwner]) async throws -> Choice? {
        try await select(in: scopes, eligible: eligible, mode: .regionOrWindow, pixels: nil)
    }

    static func selectWindow(in scopes: [WindowPickerScope],
                             eligible: [CaptureWindowIdentity: WindowPickerOwner]) async throws -> Choice? {
        try await select(in: scopes, eligible: eligible, mode: .single, pixels: nil)
    }

    static func selectScreenshot(in scope: WindowPickerScope, eligible: [CaptureWindowIdentity: WindowPickerOwner],
                                 startingIn start: ScreenshotMode, settings: CaptureRegionSettings,
                                 outline: RegionSelectionOutline, pixels: CapturePixelInspector.Settings?,
                                 pin: ScreenshotPinRequest? = nil) async throws -> Choice? {
        let region = Mode.region(settings, outline)
        let window: Mode = start == .windows ? .multiple : .screenshot
        let regionFits = settings.fits(on: scope.display)
        guard start != .region || regionFits else { throw DisplayCaptureError.selection }
        let initialMode = start == .region ? region : window
        let alternateMode = start == .region ? window : region
        return try await select(in: [scope], eligible: eligible, mode: initialMode, pixels: pixels,
                                alternateMode: regionFits ? alternateMode : nil, pin: pin, showsHints: settings.showsHints)
    }

    static func isModeSwitch(_ event: NSEvent) -> Bool {
        event.keyCode == 49 && event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty
    }

    static func selectRegion(in scopes: [WindowPickerScope], settings: CaptureRegionSettings, outline: RegionSelectionOutline,
                             pixels: CapturePixelInspector.Settings?) async throws -> (scope: WindowPickerScope, pixels: CGRect)? {
        guard !scopes.isEmpty else { throw DisplayCaptureError.removed }
        guard scopes.contains(where: { settings.fits(on: $0.display) }) else { throw DisplayCaptureError.selection }
        let choice = try await select(in: scopes, eligible: [:], mode: .region(settings, outline), pixels: pixels,
                                      showsHints: settings.showsHints)
        if case let .region(scope, pixels) = choice { return (scope, pixels) }
        return nil
    }

    private static func select(in scopes: [WindowPickerScope], eligible: [CaptureWindowIdentity: WindowPickerOwner],
                               mode: Mode, pixels: CapturePixelInspector.Settings?, alternateMode: Mode? = nil,
                               pin: ScreenshotPinRequest? = nil, showsHints: Bool = true) async throws -> Choice? {
        guard !scopes.isEmpty else { throw DisplayCaptureError.removed }
        for scope in scopes { try scope.validate() }
        let session = WindowPickerSession(scopes: scopes, eligible: eligible, mode: mode, pixels: pixels,
                                          alternateMode: alternateMode, pin: pin, showsHints: showsHints)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { session.present { continuation.resume(with: $0) } }
            }
        } onCancel: {
            Task { @MainActor in session.finish(.failure(CancellationError())) }
        }
    }
}

private final class WindowPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class WindowPickerSession: NSObject, NSWindowDelegate {
    private struct Overlay {
        let scope: WindowPickerScope
        let panel: NSPanel
        let inspector: CapturePixelInspector?
    }

    private let overlays: [Overlay]
    private let eligible: [CaptureWindowIdentity: WindowPickerOwner]
    private let nonactivating: Bool
    private let showsHints: Bool
    private let pin: ScreenshotPinRequest?
    private var mode: DisplayWindowOverlay.Mode
    private var alternateMode: DisplayWindowOverlay.Mode?
    private var selectedWindows: [CGDirectDisplayID: WindowPickerGroup] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var completion: ((Result<DisplayWindowOverlay.Choice?, Error>) -> Void)?

    init(scopes: [WindowPickerScope], eligible: [CaptureWindowIdentity: WindowPickerOwner], mode: DisplayWindowOverlay.Mode,
         pixels: CapturePixelInspector.Settings?, alternateMode: DisplayWindowOverlay.Mode?, pin: ScreenshotPinRequest?,
         showsHints: Bool) {
        self.eligible = eligible
        self.showsHints = showsHints
        self.mode = mode
        self.alternateMode = alternateMode
        self.pin = pin
        let nonactivating = mode.usesNonactivatingPanels && alternateMode == nil
        self.nonactivating = nonactivating
        overlays = scopes.map { scope in
            let style: NSWindow.StyleMask = nonactivating ? [.borderless, .nonactivatingPanel] : .borderless
            let panel = WindowPickerPanel(contentRect: scope.display.frame, styleMask: style, backing: .buffered, defer: false)
            let inspector = pixels.map { settings in
                CapturePixelInspector.live(on: scope.display, settings: settings) { [weak panel] in panel?.isKeyWindow == true }
            }
            return Overlay(scope: scope, panel: panel, inspector: inspector)
        }
        super.init()
        for overlay in overlays {
            let panel = overlay.panel
            panel.delegate = self
            panel.isReleasedWhenClosed = false
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            if nonactivating { panel.hidesOnDeactivate = false }
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        }
    }

    func present(_ callback: @escaping (Result<DisplayWindowOverlay.Choice?, Error>) -> Void) {
        completion = callback
        pin?.confirmSelection = { [weak self] in self?.confirmSelectionForPin() }
        for overlay in overlays {
            overlay.panel.setFrame(overlay.scope.display.frame, display: false)
            attachPicker(to: overlay)
        }

        if nonactivating {
            for overlay in overlays { overlay.panel.orderFrontRegardless() }
        } else {
            NSApp.activate()
            for overlay in overlays { overlay.panel.orderFront(nil) }
        }
        let pointer = NSEvent.mouseLocation
        let focused = overlays.first { $0.scope.display.frame.contains(pointer) } ?? overlays[0]
        focused.panel.makeKeyAndOrderFront(nil)
        if let picker = focused.panel.contentView {
            focused.panel.makeFirstResponder(picker)
        }
        refreshPointer(on: focused.panel)
        watch(NSApplication.didChangeScreenParametersNotification, on: .default) { [weak self] in
            guard let self else { return }
            do { for overlay in overlays { try overlay.scope.validate() } }
            catch { finish(.failure(error)) }
        }
        watch(NSWorkspace.activeSpaceDidChangeNotification, on: NSWorkspace.shared.notificationCenter) { [weak self] in
            self?.finish(.success(nil))
        }
        watch(NSApplication.didResignActiveNotification, on: .default) { [weak self] in
            self?.finish(.success(nil))
        }
        if nonactivating {
            watch(NSWorkspace.didActivateApplicationNotification, on: NSWorkspace.shared.notificationCenter) { [weak self] in
                self?.finish(.success(nil))
            }
        }
    }

    private func confirmSelectionForPin() {
        guard let panel = overlays.first(where: { $0.panel.isKeyWindow })?.panel else { return }
        if let picker = panel.contentView as? WindowPickerView {
            picker.confirmSelectionForPin(at: panel.mouseLocationOutsideOfEventStream)
        } else if let picker = panel.contentView as? RegionOverlayView {
            picker.confirmSelectionForPin()
        }
    }

    private func attachPicker(to overlay: Overlay) {
        let picker = makePicker(for: overlay)
        overlay.panel.contentView = picker
        overlay.panel.recalculateKeyViewLoop()
        overlay.panel.makeFirstResponder(picker)
    }

    private func switchMode() {
        guard completion != nil, let alternateMode else { return }
        self.alternateMode = mode
        mode = alternateMode
        for overlay in overlays {
            if let picker = overlay.panel.contentView as? WindowPickerView {
                selectedWindows[overlay.scope.display.id] = picker.group
            }
            overlay.inspector?.clear()
            attachPicker(to: overlay)
        }
        if let panel = overlays.first(where: { $0.panel.isKeyWindow })?.panel { refreshPointer(on: panel) }
    }

    private func makePicker(for overlay: Overlay) -> NSView {
        let scope = overlay.scope
        let onSwitch: (() -> Void)? = alternateMode == nil ? nil : { [weak self] in self?.switchMode() }
        if case let .region(settings, outline) = mode {
            return RegionOverlayView(display: scope.display, mode: settings.interactiveMode, outline: outline,
                                     inspector: overlay.inspector, takesKeyOnMouseEnter: true, switchMode: onSwitch,
                                     pin: pin, showsHints: showsHints) { [weak self] rect in
                self?.confirm(rect.map { .region(scope: scope, pixels: $0) }, on: scope)
            }
        }
        let picker = WindowPickerView(scope: scope, eligible: eligible, mode: mode, inspector: overlay.inspector,
                                      group: selectedWindows[scope.display.id], switchMode: onSwitch, pin: pin,
                                      showsHints: showsHints) { [weak self] choice in
            self?.confirm(choice, on: scope)
        }
        if mode.tracksAcrossDisplays {
            picker.onHighlightedWindow = { [weak self, weak picker] window in
                for overlay in self?.overlays ?? [] {
                    guard let other = overlay.panel.contentView as? WindowPickerView, other !== picker else { continue }
                    other.showWindowOnAnotherDisplay(window)
                }
            }
        }
        return picker
    }

    private func confirm(_ choice: DisplayWindowOverlay.Choice?, on scope: WindowPickerScope) {
        do {
            try scope.validate()
            switch choice {
            case .window(let selection), .windowRegion(let selection): try selection.validate()
            case .group(let group): try group.validate()
            case .region(let origin, let pixels):
                guard origin == scope else { throw DisplayCaptureError.changed }
                _ = try scope.display.validated(pixels)
            case .list, nil: break
            }
            finish(.success(choice))
        } catch { finish(.failure(error)) }
    }

    private func watch(_ name: Notification.Name, on center: NotificationCenter, handle: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in handle() }
        }
        observers.append((center, token))
    }

    func finish(_ result: Result<DisplayWindowOverlay.Choice?, Error>) {
        guard let callback = completion else { return }
        completion = nil
        pin?.confirmSelection = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        for overlay in overlays {
            (overlay.panel.contentView as? WindowPickerView)?.cancelPendingLookup()
            overlay.inspector?.stop()
            overlay.panel.orderOut(nil)
            overlay.panel.close()
        }
        callback(result)
    }

    func windowWillClose(_ notification: Notification) { finish(.success(nil)) }
    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        (panel.contentView as? WindowPickerView)?.cancelPendingLookup()
        overlays.first { $0.panel === panel }?.inspector?.clear()
    }
    func windowDidBecomeKey(_ notification: Notification) {
        if let panel = notification.object as? NSWindow { refreshPointer(on: panel) }
    }

    private func refreshPointer(on panel: NSWindow) {
        if let picker = panel.contentView as? WindowPickerView { picker.refreshPointer() }
        else { (panel.contentView as? RegionOverlayView)?.refreshPixelPointer() }
    }
}

@MainActor
final class WindowPickerView: NSView {
    private enum WindowAction { case captureWindow, captureRegion, toggleGroup }

    private let scope: WindowPickerScope
    private let eligible: [CaptureWindowIdentity: WindowPickerOwner]
    private let mode: DisplayWindowOverlay.Mode
    private let visibleWindows: () -> [CaptureWindowCandidate]
    private let inspector: CapturePixelInspector?
    private let switchMode: (() -> Void)?
    private let pin: ScreenshotPinRequest?
    private let finish: (DisplayWindowOverlay.Choice?) -> Void
    private let instructions = NSTextField(wrappingLabelWithString: "")
    private let showsHints: Bool
    private let countLabel = NSTextField(labelWithString: "")
    private lazy var captureButton = NSButton(title: NavewayPreferences.shared.text("Capture Selected Windows"),
                                              target: self, action: #selector(captureGroup))
    private lazy var windowRegionOutline = RegionSelectionOutline(defaults: .standard)
    private var tracking: NSTrackingArea?
    private var highlighted: WindowPickerSelection?
    private var mousePressed = false
    private var pressed: (selection: WindowPickerSelection, action: WindowAction)?
    private var modifiers: NSEvent.ModifierFlags = []
    private var regionOrigin: CGPoint?
    private var region: CGRect?
    private var windowOnAnotherDisplay: CaptureWindowCandidate?
    private(set) var group: WindowPickerGroup
    private var groupChanged = false
    private var nextLookup: ContinuousClock.Instant?
    private var pendingLookup: Task<Void, Never>?
    private var pendingPoint: CGPoint?
    var onHighlightedWindow: ((CaptureWindowCandidate?) -> Void)?
    private var selectingMultiple: Bool { mode == .multiple || !group.selections.isEmpty }
    private var allowsWindowRegion: Bool { mode == .screenshot && !selectingMultiple }
    private var selectingWindowRegion: Bool { (pressed?.action ?? action(for: modifiers)) == .captureRegion }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(scope: WindowPickerScope, eligible: [CaptureWindowIdentity: WindowPickerOwner], mode: DisplayWindowOverlay.Mode,
         visibleWindows: @escaping () -> [CaptureWindowCandidate] = CaptureWindowCandidate.visible,
         inspector: CapturePixelInspector? = nil, group: WindowPickerGroup? = nil, switchMode: (() -> Void)? = nil,
         pin: ScreenshotPinRequest? = nil, showsHints: Bool = true,
         finish: @escaping (DisplayWindowOverlay.Choice?) -> Void) {
        self.scope = scope
        self.eligible = eligible
        self.mode = mode
        self.visibleWindows = visibleWindows
        self.showsHints = showsHints || !mode.supportsGroups
        self.inspector = inspector
        self.switchMode = switchMode
        self.pin = pin
        self.finish = finish
        self.group = group ?? WindowPickerGroup(scope: scope)
        super.init(frame: CGRect(origin: .zero, size: scope.display.frame.size))
        inspector?.onUpdate = { [weak self] in self?.needsDisplay = true }

        let prefs = NavewayPreferences.shared
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        instructions.textColor = .white
        instructions.preferredMaxLayoutWidth = max(160, min(480, scope.display.frame.width - 50))
        countLabel.textColor = .white
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let list = NSButton(title: prefs.text("Choose from List…"), target: self, action: #selector(chooseFromList))
        let buttons = NSStackView(views: mode.supportsGroups ? [list, captureButton] : [list])
        buttons.spacing = 8
        let views: [NSView]
        if mode == .regionOrWindow { views = [instructions] }
        else if mode.supportsGroups { views = [instructions, countLabel, buttons] }
        else { views = [instructions, buttons] }
        let actions = NSStackView(views: views)
        actions.appearance = NSAppearance(named: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                                          ? .accessibilityHighContrastDarkAqua : .darkAqua)
        actions.orientation = .vertical
        actions.alignment = .leading
        actions.spacing = 6
        actions.edgeInsets = NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11)
        actions.wantsLayer = true
        actions.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        actions.layer?.cornerRadius = 7
        actions.translatesAutoresizingMaskIntoConstraints = false
        addSubview(actions)
        NSLayoutConstraint.activate([
            actions.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            actions.topAnchor.constraint(equalTo: topAnchor, constant: 14)
        ])
        updateControls()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let activity: NSTrackingArea.Options = mode.tracksAcrossDisplays ? .activeAlways : .activeInKeyWindow
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, activity, .inVisibleRect],
                                 owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func refreshPointer() {
        updateModifiers(NSEvent.modifierFlags)
        if let window { refresh(at: window.mouseLocationOutsideOfEventStream) }
    }

    private func action(for flags: NSEvent.ModifierFlags) -> WindowAction {
        if selectingMultiple || (mode.supportsGroups && flags.contains(.shift)) { return .toggleGroup }
        let keys = flags.intersection([.option, .command, .control, .function])
        return allowsWindowRegion && keys == .option ? .captureRegion : .captureWindow
    }

    private func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        let wasSelectingRegion = selectingWindowRegion
        modifiers = flags
        updateRegionPrompt(ifChangedFrom: wasSelectingRegion)
    }

    private func updateRegionPrompt(ifChangedFrom previous: Bool) {
        guard selectingWindowRegion != previous else { return }
        updateControls()
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        updateModifiers(event.modifierFlags)
        super.flagsChanged(with: event)
    }

    private func hit(at point: CGPoint) -> WindowPickerSelection? {
        guard let window, let overlay = CGWindowID(exactly: window.windowNumber) else { return nil }
        let local = convert(point, from: nil)
        return WindowPickerSelection.hit(at: scope.globalPoint(from: local),
                                         ignoring: .init(id: overlay, owner: ProcessInfo.processInfo.processIdentifier),
                                         in: visibleWindows(), eligible: eligible, scope: scope)
    }

    private func refresh(at point: CGPoint) {
        inspector?.move(to: convert(point, from: nil))
        guard region == nil else { return }
        let global = scope.globalPoint(from: convert(point, from: nil))
        guard let deadline = nextLookup, ContinuousClock.now < deadline,
              highlighted?.window.frame.contains(global) != false else {
            show(hit(at: point))
            return
        }

        // A move can be the final event before the pointer stops. Sample only the latest point.
        pendingPoint = point
        guard pendingLookup == nil else { return }
        pendingLookup = Task { [weak self] in
            // A busy main actor may not start this task until the next sample is already due.
            if ContinuousClock.now < deadline {
                try? await Task.sleep(until: deadline, clock: .continuous)
            }
            guard !Task.isCancelled, let self, let point = self.pendingPoint else { return }
            self.show(self.hit(at: point))
        }
    }

    fileprivate func cancelPendingLookup() {
        pendingLookup?.cancel()
        pendingLookup = nil
        pendingPoint = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelPendingLookup()
        super.viewWillMove(toWindow: newWindow)
    }

    private func show(_ selection: WindowPickerSelection?) {
        cancelPendingLookup()
        nextLookup = .now + .milliseconds(50)
        let changed = highlighted?.window != selection?.window
        highlighted = selection
        if selection != nil { windowOnAnotherDisplay = nil }
        if changed {
            needsDisplay = true
            onHighlightedWindow?(selection?.window)
        }
    }

    func showWindowOnAnotherDisplay(_ window: CaptureWindowCandidate?) {
        cancelPendingLookup()
        guard highlighted != nil || windowOnAnotherDisplay != window else { return }
        highlighted = nil
        windowOnAnotherDisplay = window
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        updateModifiers(event.modifierFlags)
        refresh(at: event.locationInWindow)
    }
    override func mouseEntered(with event: NSEvent) {
        if mode.tracksAcrossDisplays, let window, !window.isKeyWindow { window.makeKey() }
        nextLookup = nil
        updateModifiers(event.modifierFlags)
        refresh(at: event.locationInWindow)
    }
    override func mouseExited(with event: NSEvent) {
        show(nil)
        nextLookup = nil
        inspector?.leave()
    }

    override func mouseDragged(with event: NSEvent) {
        updateRegion(at: event.locationInWindow)
        if region == nil { refresh(at: event.locationInWindow) }
    }

    private func updateRegion(at point: CGPoint) {
        guard let regionOrigin else { return }
        let local = convert(point, from: nil)
        guard region != nil || hypot(local.x - regionOrigin.x, local.y - regionOrigin.y) >= 4 else { return }
        if region == nil {
            cancelPendingLookup()
            highlighted = nil
            windowOnAnotherDisplay = nil
            onHighlightedWindow?(nil)
        }
        region = scope.display.drag(from: regionOrigin, to: local)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        updateModifiers(event.modifierFlags)
        mousePressed = true
        if mode == .regionOrWindow { regionOrigin = convert(event.locationInWindow, from: nil) }
        let current = hit(at: event.locationInWindow)
        pressed = WindowPickerSelection.confirm(highlighted, current: current).map { ($0, action(for: event.modifierFlags)) }
        show(current)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            let wasSelectingRegion = selectingWindowRegion
            mousePressed = false
            pressed = nil
            modifiers = event.modifierFlags
            regionOrigin = nil
            if region != nil { region = nil; needsDisplay = true }
            updateRegionPrompt(ifChangedFrom: wasSelectingRegion)
        }
        updateRegion(at: event.locationInWindow)
        if let region {
            if !region.isEmpty { finish(.region(scope: scope, pixels: region)) }
            else { show(hit(at: event.locationInWindow)) }
            return
        }
        let current = hit(at: event.locationInWindow)
        if let pressed, let selection = WindowPickerSelection.confirm(highlighted, current: current,
                                                                       pressed: pressed.selection, requiresPress: true) {
            choose(selection, action: pressed.action)
        } else { show(current) }
    }

    override func keyDown(with event: NSEvent) {
        if (switchMode != nil || mode == .single), DisplayWindowOverlay.isModeSwitch(event) {
            guard !event.isARepeat, !mousePressed else { return }
            if let switchMode { switchMode() }
            else { chooseFromList() }
            return
        }
        if let inspector, let window, inspector.handleCopy(event, at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) { return }
        switch event.keyCode {
        case 53: finish(nil)
        case 36, 76:
            if event.isARepeat || mousePressed { return }
            let togglesWindow = mode.supportsGroups && event.modifierFlags.contains(.shift)
            if selectingMultiple, !togglesWindow { captureGroup(); return }
            guard let window else { return }
            let current = hit(at: window.mouseLocationOutsideOfEventStream)
            if let selection = WindowPickerSelection.confirm(highlighted, current: current) {
                choose(selection, action: action(for: event.modifierFlags))
            }
            else { show(current) }
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { finish(nil) }

    func confirmSelectionForPin(at point: CGPoint) {
        if selectingMultiple {
            if group.selections.isEmpty { updateControls() }
            else { captureGroup() }
            return
        }
        let current = hit(at: point)
        guard let selection = WindowPickerSelection.confirm(highlighted, current: current,
                                                            pressed: pressed?.selection, requiresPress: mousePressed) else {
            show(current)
            updateControls()
            return
        }
        choose(selection, action: pressed?.action == .captureRegion ? .captureRegion : .captureWindow)
    }

    private func choose(_ selection: WindowPickerSelection, action: WindowAction) {
        switch action {
        case .captureWindow: finish(.window(selection))
        case .captureRegion: finish(.windowRegion(selection))
        case .toggleGroup: toggle(selection)
        }
    }

    @objc private func chooseFromList() { finish(.list(selectingMultiple ? group : nil)) }

    @objc private func captureGroup() {
        guard !group.selections.isEmpty else { return }
        if group.removeChangedWindows(in: visibleWindows()) {
            groupChanged = true
            updateControls()
            needsDisplay = true
            return
        }
        finish(.group(group))
    }

    private func toggle(_ selection: WindowPickerSelection) {
        group.toggle(selection)
        groupChanged = false
        updateControls()
        needsDisplay = true
    }

    private func updateControls() {
        let prefs = NavewayPreferences.shared
        let prompt: String
        if mode == .regionOrWindow {
            prompt = prefs.text("Click a highlighted window or drag a region · Esc to cancel")
        } else if mode == .single {
            prompt = prefs.text("Hover over a window · Click or press Return · Space for list · Esc to cancel")
        } else if selectingMultiple {
            prompt = prefs.text("Click to add or remove windows · Return to capture · Esc to cancel")
        } else if selectingWindowRegion {
            prompt = prefs.text("Click or press Return to capture the screen area, including overlapping content · Esc to cancel")
        } else {
            prompt = prefs.text("Click or press Return to capture · Shift-click to select multiple · Esc to cancel")
        }
        let copyHint = inspector == nil ? "" : " · \(prefs.text("C copies the color under the pointer"))"
        let switchHint = switchMode == nil ? "" : " · \(prefs.text("Space to select a region"))"
        let cropHint = allowsWindowRegion && !selectingWindowRegion ? " · \(prefs.text("Hold Option for the window's screen area"))" : ""
        let pinHint = pin.map { " · \($0.hint)" } ?? ""
        let review = groupChanged ? prefs.text("Some selected windows changed. Review the selection before capturing.") : nil
        let guidance = [review, prompt + cropHint + switchHint + pinHint + copyHint].compactMap { $0 }.joined(separator: "\n")
        let warnings = [review, selectingWindowRegion ? prompt : nil].compactMap { $0 }.joined(separator: "\n")
        instructions.stringValue = showsHints ? guidance : warnings
        instructions.isHidden = instructions.stringValue.isEmpty
        let count = group.selections.count
        let summary = String(format: prefs.text("%lld selected"), locale: prefs.locale, count)
        countLabel.stringValue = summary
        countLabel.isHidden = count == 0
        if mode.supportsGroups { captureButton.isEnabled = count > 0 }
        setAccessibilityLabel(count == 0 ? guidance : "\(guidance) · \(summary)")
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { inspector?.draw(in: bounds) }
        NSColor.black.withAlphaComponent(0.25).setFill()
        dirtyRect.fill()
        if let region {
            if !region.isEmpty { RegionSelectionOutline().draw(in: scope.display.points(region)) }
            return
        }
        NSColor.controlAccentColor.setStroke()
        for selection in group.selections {
            guard let outline = scope.outline(for: selection.window.frame) else { continue }
            NSColor.controlAccentColor.withAlphaComponent(0.17).setFill()
            outline.fill()
            let border = NSBezierPath(rect: outline.insetBy(dx: 1, dy: 1))
            border.lineWidth = 3
            border.stroke()
        }
        guard let window = highlighted?.window ?? windowOnAnotherDisplay, !group.identities.contains(window.identity),
              let outline = scope.outline(for: window.frame) else { return }
        if selectingWindowRegion, let bounds = try? highlighted?.visibleRegion() {
            windowRegionOutline.draw(in: scope.display.points(bounds))
            return
        }
        let border = NSBezierPath(rect: outline.insetBy(dx: 1, dy: 1))
        border.lineWidth = 2
        if selectingMultiple { border.setLineDash([5, 3], count: 2, phase: 0) }
        border.stroke()
    }
}
