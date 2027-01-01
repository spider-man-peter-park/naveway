import AppKit

@MainActor
enum DisplayRegionOverlay {
    enum Mode {
        case drag, fixed(Int, Int), ratio(CaptureRatio), ruler, element(MeasurementPixels, Int, includesHexPrefix: Bool)
        case adjustScroll(initial: CGRect, direction: ScrollDirection?)
    }

    static func select(on display: CaptureDisplay, mode: Mode, outline: RegionSelectionOutline,
                       pixels: CapturePixelInspector.Settings? = nil) async throws -> CGRect? {
        let target = try display.requireConnected(in: CaptureDisplay.connected())
        if case let .fixed(width, height) = mode { _ = try target.fixed(at: .zero, width: width, height: height) }
        if case let .adjustScroll(initial, _) = mode { _ = try target.validated(initial) }
        let overlay = OverlaySession(display: target, mode: mode, outline: outline, pixels: pixels)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { overlay.present { continuation.resume(with: $0) } }
            }
        } onCancel: {
            Task { @MainActor in overlay.finish(.failure(CancellationError())) }
        }
    }
}

private final class RegionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class OverlaySession: NSObject, NSWindowDelegate {
    let display: CaptureDisplay
    let mode: DisplayRegionOverlay.Mode
    let outline: RegionSelectionOutline
    let panel: NSPanel
    private let inspector: CapturePixelInspector?
    private var completion: ((Result<CGRect?, Error>) -> Void)?
    private var observer: NSObjectProtocol?

    init(display: CaptureDisplay, mode: DisplayRegionOverlay.Mode, outline: RegionSelectionOutline, pixels: CapturePixelInspector.Settings?) {
        self.display = display
        self.mode = mode
        self.outline = outline
        let window = RegionPanel(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel = window
        inspector = pixels.map { settings in
            CapturePixelInspector.live(on: display, settings: settings) { [weak window] in window?.isKeyWindow == true }
        }
        super.init()
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    func present(_ callback: @escaping (Result<CGRect?, Error>) -> Void) {
        completion = callback
        let overlay = RegionOverlayView(display: display, mode: mode, outline: outline, inspector: inspector) { [weak self] rect in
            self?.finish(.success(rect))
        }
        panel.contentView = overlay
        panel.setFrame(display.frame, display: false)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(overlay)
        overlay.refreshPixelPointer()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                do {
                    let current = try self.display.requireConnected(in: CaptureDisplay.connected())
                    self.panel.setFrame(current.frame, display: true)
                } catch { self.finish(.failure(error)) }
            }
        }
    }

    func finish(_ result: Result<CGRect?, Error>) {
        guard let callback = completion else { return }
        completion = nil
        inspector?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        panel.orderOut(nil)
        panel.close()
        callback(result)
    }

    func windowWillClose(_ notification: Notification) { if completion != nil { finish(.success(nil)) } }
    func windowDidResignKey(_ notification: Notification) { inspector?.clear() }
    func windowDidBecomeKey(_ notification: Notification) { (panel.contentView as? RegionOverlayView)?.refreshPixelPointer() }
}

@MainActor
final class RegionOverlayView: NSView {
    let display: CaptureDisplay
    let mode: DisplayRegionOverlay.Mode
    private let outline: RegionSelectionOutline
    private let inspector: CapturePixelInspector?
    private let takesKeyOnMouseEnter: Bool
    let showsInstructions: Bool
    private let switchMode: (() -> Void)?
    private let pin: ScreenshotPinRequest?
    private let copyColor: @MainActor (String) -> Void
    let finish: (CGRect?) -> Void
    private var samplePoint: CGPoint?
    private var frozen = false
    private var start: CGPoint?
    private var selection: CGRect?
    private var tracking: NSTrackingArea?
    private var draggedEdge: (edge: ScrollRegionEdge, grabOffset: CGFloat)?
    private static let adjustmentPrompt = "Drag a selection edge · Return to apply · Esc to cancel"
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(display: CaptureDisplay, mode: DisplayRegionOverlay.Mode, outline: RegionSelectionOutline, inspector: CapturePixelInspector? = nil,
         takesKeyOnMouseEnter: Bool = false, switchMode: (() -> Void)? = nil,
         pin: ScreenshotPinRequest? = nil, showsHints: Bool = true,
         copyColor: @escaping @MainActor (String) -> Void = copyToClipboard, finish: @escaping (CGRect?) -> Void) {
        self.display = display
        self.mode = mode
        self.outline = outline
        self.inspector = inspector
        self.takesKeyOnMouseEnter = takesKeyOnMouseEnter
        switch mode {
        case .drag, .ratio:
            showsInstructions = showsHints
        case let .fixed(width, height):
            showsInstructions = showsHints || (try? display.fixed(at: .zero, width: width, height: height)) == nil
        case .ruler, .element, .adjustScroll:
            showsInstructions = true
        }
        self.switchMode = switchMode
        self.pin = pin
        self.copyColor = copyColor
        self.finish = finish
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        inspector?.onUpdate = { [weak self] in self?.needsDisplay = true }
        setAccessibilityElement(true)
        let prefs = NavewayPreferences.shared
        if case let .adjustScroll(initial, _) = mode {
            selection = initial
            setAccessibilityLabel(prefs.text(Self.adjustmentPrompt))
            setAccessibilityHelp(prefs.text("Arrow keys expand the selected edge. Hold Shift to shrink it."))
        } else {
            setAccessibilityLabel("\(display.name) · \(instructions(using: prefs))")
            if inspector != nil { setAccessibilityHelp(prefs.text("C copies the color under the pointer")) }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if case let .adjustScroll(_, direction) = mode, let selection {
            let rect = display.points(selection)
            for edge in ScrollRegionEdge.adjustable(direction: direction) {
                addCursorRect(edge.hitArea(in: rect), cursor: edge.isHorizontal ? .resizeUpDown : .resizeLeftRight)
            }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(next); tracking = next
    }

    private func location(_ pointInWindow: CGPoint) -> CGPoint {
        guard let window else { return convert(pointInWindow, from: nil) }
        return display.localPoint(atGlobalPoint: window.convertPoint(toScreen: pointInWindow), currentFrame: window.frame)
    }

    func refreshPixelPointer() {
        if case .fixed = mode { updateFromCursor() }
        else if let window { inspector?.move(to: location(window.mouseLocationOutsideOfEventStream)) }
    }

    private func update(_ event: NSEvent) {
        let point = location(event.locationInWindow)
        inspector?.move(to: point)
        samplePoint = display.localPixels(point)
        switch mode {
        case let .ratio(ratio): if let start { selection = ratio.region(from: start, to: point, display: display) }
        case let .element(snapshot, tolerance, _):
            samplePoint = CapturePixelRequest(point: point, display: display)?.pixel
            let region = start.map { display.drag(from: $0, to: point) } ?? .zero
            if region.width > 3 && region.height > 3 {
                let center = CGPoint(x: region.midX, y: region.midY)
                if event.type == .leftMouseDragged && !ElementMeasurement.canPreview(region) {
                    selection = region
                } else {
                    selection = ElementMeasurement.display(snapshot).enclosed(in: region, tolerance: tolerance)
                        ?? snapshot.span(at: center, tolerance: tolerance, inside: region)
                }
            } else if !frozen || start != nil {
                selection = samplePoint.flatMap { snapshot.span(at: $0, tolerance: tolerance) }
            }
        case let .fixed(width, height): selection = try? display.fixed(at: point, width: width, height: height)
        case .drag, .ruler: if let start { selection = display.drag(from: start, to: point) }
        case .adjustScroll:
            if let grabbed = draggedEdge, let samplePoint {
                move(grabbed.edge, to: grabbed.edge.coordinate(samplePoint) - grabbed.grabOffset)
            }
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        switch mode {
        case .fixed, .element: if !frozen { update(event) }
        default: inspector?.move(to: location(event.locationInWindow))
        }
    }
    override func mouseEntered(with event: NSEvent) {
        if takesKeyOnMouseEnter, let window, !window.isKeyWindow { window.makeKey() }
        if case .fixed = mode { update(event) }
        else { inspector?.move(to: location(event.locationInWindow)) }
    }
    override func mouseExited(with event: NSEvent) {
        if takesKeyOnMouseEnter, case .fixed = mode, start == nil {
            selection = nil
            needsDisplay = true
        }
        inspector?.leave()
    }
    override func mouseDown(with event: NSEvent) {
        let point = location(event.locationInWindow)
        if case let .adjustScroll(_, direction) = mode, let selection {
            let rect = display.points(selection)
            let edge = ScrollRegionEdge.adjustable(direction: direction).filter { $0.hitArea(in: rect).contains(point) }.min {
                abs($0.coordinate(point) - $0.coordinate($0.position(in: rect))) <
                abs($1.coordinate(point) - $1.coordinate($1.position(in: rect)))
            }
            if let edge {
                let grab = edge.coordinate(display.localPixels(point)) - edge.coordinate(edge.position(in: selection))
                draggedEdge = (edge, grab)
            }
            return
        }
        start = point
        update(event)
    }
    override func mouseDragged(with event: NSEvent) {
        guard start != nil || draggedEdge != nil else { return }
        update(event)
    }
    override func mouseUp(with event: NSEvent) {
        // The gesture may have started before this picker took over.
        guard start != nil || draggedEdge != nil else { return }
        update(event)
        start = nil
        if case .adjustScroll = mode { draggedEdge = nil; return }
        if case .ruler = mode { return }
        if case .element = mode { frozen = true; return }
        if let selection, selection.width > 0, selection.height > 0 { finish(selection) }
    }
    override func keyDown(with event: NSEvent) {
        if let switchMode, DisplayWindowOverlay.isModeSwitch(event) {
            if !event.isARepeat && start == nil { switchMode() }
            return
        }
        if event.keyCode == 53 { finish(nil) }
        else if event.keyCode == 36 || event.keyCode == 76 {
            guard !event.isARepeat, start == nil, draggedEdge == nil else { return }
            if case .ruler = mode { finish(selection); return }
            guard let selection, !selection.isEmpty else { return }
            finish(selection)
        }
        else if nudgeEdge(event) { return }
        else if let inspector, let window, inspector.handleCopy(event, at: location(window.mouseLocationOutsideOfEventStream)) { return }
        else if event.charactersIgnoringModifiers?.lowercased() == "c",
                case let .element(snapshot, _, includesHexPrefix) = mode {
            guard CapturePixelInspector.isCopyKey(event), let samplePoint,
                  let hex = snapshot.hex(at: samplePoint, includingPrefix: includesHexPrefix) else { return }
            copyColor(hex)
        } else if event.keyCode == 49, case .element = mode {
            guard DisplayWindowOverlay.isModeSwitch(event), !event.isARepeat, start == nil else { return }
            frozen = false
            updateFromCursor()
        }
        else { super.keyDown(with: event) }
    }

    private func move(_ edge: ScrollRegionEdge, to coordinate: CGFloat) {
        guard case let .adjustScroll(initial, _) = mode, let selection else { return }
        self.selection = edge.move(to: coordinate, in: selection, bounds: display.fullRect, anchor: initial)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func nudgeEdge(_ event: NSEvent) -> Bool {
        guard case let .adjustScroll(_, direction) = mode, let selection,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let edge: ScrollRegionEdge
        switch event.keyCode {
        case 123: edge = .left
        case 124: edge = .right
        case 125: edge = .bottom
        case 126: edge = .top
        default: return false
        }
        guard ScrollRegionEdge.adjustable(direction: direction).contains(edge) else { return false }
        let step = event.modifierFlags.contains(.shift) ? -edge.outwardStep : edge.outwardStep
        move(edge, to: edge.coordinate(edge.position(in: selection)) + step)
        return true
    }
    private func updateFromCursor() {
        guard let window, let event = NSEvent.mouseEvent(with: .mouseMoved, location: window.mouseLocationOutsideOfEventStream,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        update(event)
    }
    override func cancelOperation(_ sender: Any?) { finish(nil) }

    func confirmSelectionForPin() {
        if let selection, !selection.isEmpty {
            finish(selection)
        } else {
            setAccessibilityLabel("\(display.name) · \(instructions(using: NavewayPreferences.shared))")
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { inspector?.draw(in: bounds) }
        NSColor.black.withAlphaComponent(0.2).setFill()
        dirtyRect.fill()
        if showsInstructions {
            let prefs = NavewayPreferences.shared
            let copyHint = inspector == nil ? "" : " · \(prefs.text("C copies the color under the pointer"))"
            label(instructions(using: prefs) + copyHint, near: CGPoint(x: 14, y: 14))
        }
        guard let selection else { return }
        let rect = display.points(selection)
        outline.draw(in: rect)
        if case .ruler = mode {
            let ticks = NSBezierPath()
            // Space the ticks in raster pixels; backing scale may differ between displays.
            for x in stride(from: 0, through: Int(selection.width), by: 25) {
                let xx = rect.minX + CGFloat(x) * display.frame.width / display.pixels.width
                ticks.move(to: CGPoint(x: xx, y: rect.minY))
                ticks.line(to: CGPoint(x: xx, y: rect.minY + (x.isMultiple(of: 100) ? 10 : 5)))
            }
            for y in stride(from: 0, through: Int(selection.height), by: 25) {
                let yy = rect.minY + CGFloat(y) * display.frame.height / display.pixels.height
                ticks.move(to: CGPoint(x: rect.minX, y: yy))
                ticks.line(to: CGPoint(x: rect.minX + (y.isMultiple(of: 100) ? 10 : 5), y: yy))
            }
            NSColor.systemYellow.setStroke(); ticks.stroke()
        }
        let dimensions = String(format: "%d × %d px   ·   %.1f × %.1f pt",
                                Int(selection.width), Int(selection.height), rect.width, rect.height)
        label(dimensions, near: CGPoint(x: rect.minX + 3, y: rect.maxY + 5))
        if case let .adjustScroll(_, direction) = mode {
            outline.color.setFill()
            outline.contrastColor.setStroke()
            for edge in ScrollRegionEdge.adjustable(direction: direction) {
                let center = edge.position(in: rect)
                let w: CGFloat = edge.isHorizontal ? 18 : 8, h: CGFloat = edge.isHorizontal ? 8 : 18
                let handle = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
                let path = NSBezierPath(roundedRect: handle, xRadius: 3, yRadius: 3)
                path.fill()
                path.stroke()
            }
        }
    }

    private func prompt(using prefs: NavewayPreferences) -> String {
        switch mode {
        case .drag, .ratio(.free): return prefs.text("Drag a capture region · Esc to cancel")
        case let .fixed(w, h):
            guard (try? display.fixed(at: .zero, width: w, height: h)) != nil else {
                return prefs.text(DisplayCaptureError.selection.localizedDescription)
            }
            return String(format: prefs.text("Position %lld × %lld px and click · Esc to cancel"), w, h)
        case .ruler: return prefs.text("Drag to measure · Return to finish · Esc to close")
        case let .ratio(ratio): return String(format: prefs.text("Drag a %@ region · Esc to cancel"), prefs.text(ratio.rawValue))
        case let .element(snapshot, _, includesHexPrefix):
            let sample = samplePoint.flatMap { snapshot.hex(at: $0, includingPrefix: includesHexPrefix) } ?? ""
            return String(format: prefs.text("Hover for color spans · Drag around an element · Click locks · Space unlocks · C copies %@ · Return copies the selection"), sample)
        case .adjustScroll: return prefs.text(Self.adjustmentPrompt)
        }
    }

    private func instructions(using prefs: NavewayPreferences) -> String {
        let switchHint = switchMode == nil ? "" : " · \(prefs.text("Space to select a window"))"
        let pinHint = pin.map { " · \($0.hint)" } ?? ""
        return prompt(using: prefs) + switchHint + pinHint
    }

    private func label(_ string: String, near point: CGPoint) {
        let text = NSString(string: string)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                                                         .foregroundColor: NSColor.white]
        let width = max(1, bounds.width - 14)
        let measured = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                         options: .usesLineFragmentOrigin, attributes: attributes).size
        let size = CGSize(width: min(width, ceil(measured.width)), height: ceil(measured.height))
        let origin = CGPoint(x: min(max(point.x, 1), max(1, bounds.width - size.width - 12)),
                             y: min(max(point.y, 1), max(1, bounds.height - size.height - 8)))
        NSColor.black.withAlphaComponent(0.82).setFill()
        NSBezierPath(roundedRect: CGRect(origin: origin, size: CGSize(width: size.width + 12, height: size.height + 8)),
                     xRadius: 4, yRadius: 4).fill()
        text.draw(with: CGRect(origin: CGPoint(x: origin.x + 6, y: origin.y + 4), size: size),
                  options: .usesLineFragmentOrigin, attributes: attributes)
    }
}
