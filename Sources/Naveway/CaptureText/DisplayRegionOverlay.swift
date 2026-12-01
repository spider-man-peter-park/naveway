import AppKit

@MainActor
enum DisplayRegionOverlay {
    enum Mode { case drag, fixed(Int, Int), ratio(CaptureRatio), ruler, element(MeasurementPixels, Int) }

    static func select(on display: CaptureDisplay, mode: Mode) async throws -> CGRect? {
        let target = try display.requireConnected(in: CaptureDisplay.connected())
        if case let .fixed(width, height) = mode { _ = try target.fixed(at: .zero, width: width, height: height) }
        let overlay = OverlaySession(display: target, mode: mode)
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
    let panel: NSPanel
    private var completion: ((Result<CGRect?, Error>) -> Void)?
    private var observer: NSObjectProtocol?

    init(display: CaptureDisplay, mode: DisplayRegionOverlay.Mode) {
        self.display = display; self.mode = mode
        panel = RegionPanel(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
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
        let overlay = RegionOverlayView(display: display, mode: mode) { [weak self] rect in self?.finish(.success(rect)) }
        panel.contentView = overlay
        panel.setFrame(display.frame, display: false)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(overlay)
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
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        panel.orderOut(nil)
        panel.close()
        callback(result)
    }

    func windowWillClose(_ notification: Notification) { if completion != nil { finish(.success(nil)) } }
}

@MainActor
private final class RegionOverlayView: NSView {
    let display: CaptureDisplay
    let mode: DisplayRegionOverlay.Mode
    let finish: (CGRect?) -> Void
    private var samplePoint: CGPoint?
    private var frozen = false
    private var start: CGPoint?
    private var selection: CGRect?
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(display: CaptureDisplay, mode: DisplayRegionOverlay.Mode, finish: @escaping (CGRect?) -> Void) {
        self.display = display; self.mode = mode; self.finish = finish
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        setAccessibilityElement(true)
        setAccessibilityLabel("Display measurement on \(display.name). Drag to measure, or press Escape to close.")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(next); tracking = next
    }

    private func location(_ event: NSEvent) -> CGPoint {
        guard let window else { return convert(event.locationInWindow, from: nil) }
        return display.localPoint(atGlobalPoint: window.convertPoint(toScreen: event.locationInWindow), currentFrame: window.frame)
    }

    private func update(_ event: NSEvent) {
        let point = location(event)
        samplePoint = display.localPixels(point)
        switch mode {
        case let .ratio(ratio): if let start { selection = ratio.region(from: start, to: point, display: display) }
        case let .element(snapshot, tolerance):
            if let start {
                let region = display.drag(from: start, to: point)
                if region.width > 3 && region.height > 3 {
                    let center = CGPoint(x: region.midX, y: region.midY)
                    selection = snapshot.span(at: center, tolerance: tolerance, inside: region)
                } else { selection = snapshot.span(at: display.localPixels(point), tolerance: tolerance) }
            } else if !frozen { selection = snapshot.span(at: display.localPixels(point), tolerance: tolerance) }
        case let .fixed(width, height): selection = try? display.fixed(at: point, width: width, height: height)
        case .drag, .ruler: if let start { selection = display.drag(from: start, to: point) }
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        switch mode { case .fixed, .element: if !frozen { update(event) }; default: break }
    }
    override func mouseDown(with event: NSEvent) { start = location(event); update(event) }
    override func mouseDragged(with event: NSEvent) { update(event) }
    override func mouseUp(with event: NSEvent) {
        update(event)
        start = nil
        if case .ruler = mode { return }
        if case .element = mode { frozen = true; return }
        if let selection, selection.width > 0, selection.height > 0 { finish(selection) }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finish(nil) }
        else if event.keyCode == 36 { finish(selection) }
        else if event.charactersIgnoringModifiers?.lowercased() == "c",
                case let .element(snapshot, _) = mode, let samplePoint, let hex = snapshot.hex(at: samplePoint) {
            copyToClipboard(hex)
        } else if event.keyCode == 49, case .element = mode { frozen = false; updateFromCursor() }
        else { super.keyDown(with: event) }
    }
    private func updateFromCursor() {
        guard let window, let event = NSEvent.mouseEvent(with: .mouseMoved, location: window.mouseLocationOutsideOfEventStream,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        update(event)
    }
    override func cancelOperation(_ sender: Any?) { finish(nil) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.2).setFill()
        dirtyRect.fill()
        let prompt: String
        switch mode {
        case .drag: prompt = "Drag a capture region · Esc to cancel"
        case let .fixed(w, h): prompt = "Position \(w) × \(h) px and click · Esc to cancel"
        case .ruler: prompt = "Drag to measure · Return to finish · Esc to close"
        case let .ratio(ratio): prompt = "Drag a " + ratio.rawValue + " region · Esc to cancel"
        case let .element(snapshot, _):
            let sample = samplePoint.flatMap { snapshot.hex(at: $0) } ?? ""
            prompt = "Hover to measure · Drag around an element · Click to lock · Space to unlock · C copies " + sample + " · Return copies region"
        }
        label(prompt, near: CGPoint(x: 14, y: 14))
        guard let selection else { return }
        let rect = display.points(selection)
        let outline = NSBezierPath(rect: rect)
        NSColor.white.setStroke(); outline.lineWidth = 2; outline.stroke()
        NSColor.black.setStroke(); outline.lineWidth = 0.75; outline.stroke()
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
    }

    private func label(_ string: String, near point: CGPoint) {
        let text = NSString(string: string)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                                                         .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attributes)
        let origin = CGPoint(x: min(max(point.x, 1), max(1, bounds.width - size.width - 12)),
                             y: min(max(point.y, 1), max(1, bounds.height - size.height - 8)))
        NSColor.black.withAlphaComponent(0.82).setFill()
        NSBezierPath(roundedRect: CGRect(origin: origin, size: CGSize(width: size.width + 12, height: size.height + 8)),
                     xRadius: 4, yRadius: 4).fill()
        text.draw(at: CGPoint(x: origin.x + 6, y: origin.y + 4), withAttributes: attributes)
    }
}
