import AppKit

struct CapturePixelRequest: Equatable {
    let pixel: CGPoint
    let region: CGRect
    let captureRegion: CGRect

    init?(point: CGPoint, display: CaptureDisplay) {
        let size = display.frame.size
        let pixels = display.pixels
        guard point.x.isFinite, point.y.isFinite, size.width > 0, size.height > 0, pixels.width >= 1, pixels.height >= 1,
              CGRect(origin: .zero, size: size).contains(point) else { return nil }
        pixel = CGPoint(x: min(pixels.width - 1, floor(point.x * pixels.width / size.width)),
                        y: min(pixels.height - 1, floor(point.y * pixels.height / size.height)))
        let width = min(15, pixels.width), height = min(15, pixels.height)
        region = CGRect(x: min(max(0, pixel.x - 7), pixels.width - width),
                        y: min(max(0, pixel.y - 7), pixels.height - height), width: width, height: height)
        // Keep the ScreenCaptureKit source on whole points even for an odd-sized Retina patch.
        let points = display.points(region).integral
        captureRegion = display.drag(from: points.origin, to: CGPoint(x: points.maxX, y: points.maxY))
        guard captureRegion.contains(region) else { return nil }
    }
}

@MainActor
final class CapturePixelInspector {
    struct Settings {
        static let magnifierKey = "capture.showsPixelMagnifier"
        let showsMagnifier: Bool
        let includesHexPrefix: Bool
    }

    private struct Location {
        let point: CGPoint
        let request: CapturePixelRequest
    }

    private struct Reading {
        let location: Location
        let image: CGImage
        let pixels: MeasurementPixels

        func color(at pixel: CGPoint) -> MeasurementPixels.Sample? {
            pixels.color(at: CGPoint(x: pixel.x - location.request.region.minX, y: pixel.y - location.request.region.minY))
        }
    }

    private struct ColorCopy {
        let id = UUID()
        let location: Location
        let clipboardChange: Int
    }

    private let display: CaptureDisplay
    private let settings: Settings
    private let clipboard: NSPasteboard
    private let isActive: @MainActor () -> Bool
    private let capture: @MainActor (CGRect) async throws -> CGImage
    private var pointer: Location?
    private var reading: Reading?
    private var pendingCopy: ColorCopy?
    private var attemptedPreview: CapturePixelRequest?
    private var lastPreviewTime = -Double.infinity
    private var status: (text: String, point: CGPoint)?
    private var worker: Task<Void, Never>?
    private var stopped = false
    var onUpdate: (() -> Void)?

    init(display: CaptureDisplay, settings: Settings, clipboard: NSPasteboard = .general,
         isActive: @escaping @MainActor () -> Bool = { true }, capture: @escaping @MainActor (CGRect) async throws -> CGImage) {
        self.display = display
        self.settings = settings
        self.clipboard = clipboard
        self.isActive = isActive
        self.capture = capture
    }

    static func live(on display: CaptureDisplay, settings: Settings, isActive: @escaping @MainActor () -> Bool) -> CapturePixelInspector {
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        var sampler: PinnedDisplayCapture?
        return CapturePixelInspector(display: display, settings: settings, isActive: isActive) { rect in
            try scope.validate()
            if sampler == nil { sampler = try await PinnedDisplayCapture(display: display, requiringAppExclusion: true) }
            guard let sampler else { throw DisplayCaptureError.noImage }
            try Task.checkCancellation()
            let image = try await sampler.image(in: rect)
            try scope.validate()
            return image
        }
    }

    func move(to point: CGPoint) {
        guard !stopped else { return }
        guard let request = CapturePixelRequest(point: point, display: display) else { leave(); return }
        if request != pointer?.request {
            pointer = Location(point: point, request: request)
            status = nil
            onUpdate?()
        }
        if settings.showsMagnifier, request != attemptedPreview { schedule() }
    }

    func leave() {
        pointer = nil
        reading = nil
        attemptedPreview = nil
        status = nil
        onUpdate?()
    }

    func clear() {
        pendingCopy = nil
        leave()
    }

    func stop() {
        stopped = true
        worker?.cancel()
        clear()
    }

    static func isCopyKey(_ event: NSEvent) -> Bool {
        !event.isARepeat && event.charactersIgnoringModifiers?.lowercased() == "c" &&
            event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty
    }

    func handleCopy(_ event: NSEvent, at point: CGPoint) -> Bool {
        guard !stopped, Self.isCopyKey(event),
              let request = CapturePixelRequest(point: point, display: display) else { return false }
        let location = Location(point: point, request: request)
        pointer = location
        pendingCopy = ColorCopy(location: location, clipboardChange: clipboard.changeCount)
        status = nil
        schedule()
        return true
    }

    private func schedule() {
        guard worker == nil, !stopped else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            await process()
        }
    }

    private func process() async {
        defer { worker = nil }
        while !Task.isCancelled, !stopped, isActive() {
            if let pendingCopy {
                await copy(pendingCopy)
                continue
            }
            guard settings.showsMagnifier, let location = pointer, location.request != attemptedPreview else { return }
            let wait = 0.065 - (ProcessInfo.processInfo.systemUptime - lastPreviewTime)
            if wait > 0 {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                continue
            }
            attemptedPreview = location.request
            lastPreviewTime = ProcessInfo.processInfo.systemUptime
            let sample = try? await read(location)
            guard !stopped, !Task.isCancelled, isActive() else { return }
            guard pointer?.request == location.request else { continue }
            reading = sample
            onUpdate?()
        }
    }

    private func read(_ location: Location) async throws -> Reading {
        let source = location.request.captureRegion
        let patch = location.request.region.offsetBy(dx: -source.minX, dy: -source.minY)
        let frame = try await capture(source)
        guard frame.width == Int(source.width), frame.height == Int(source.height),
              let image = frame.cropping(to: patch) else {
            throw DisplayCaptureError.changed
        }
        return Reading(location: location, image: image, pixels: try MeasurementPixels(image))
    }

    private func copy(_ request: ColorCopy) async {
        let sampled = try? await read(request.location)
        guard pendingCopy?.id == request.id else { return }
        pendingCopy = nil
        guard !stopped, !Task.isCancelled, isActive() else { return }
        let prefs = NavewayPreferences.shared
        var text = prefs.text("Color unavailable")
        if clipboard.changeCount != request.clipboardChange {
            text = prefs.text("Clipboard changed")
        } else if let sampled, let color = sampled.color(at: request.location.request.pixel) {
            let hex = color.hex(includingPrefix: settings.includesHexPrefix)
            clipboard.clearContents()
            if clipboard.setString(hex, forType: .string) { text = String(format: prefs.text("%@ copied."), hex) }
            if pointer?.request == request.location.request {
                reading = sampled
                attemptedPreview = sampled.location.request
            }
        }
        status = (text, request.location.point)
        onUpdate?()
    }

    var previewHex: String? {
        guard settings.showsMagnifier, let pointer, let reading,
              reading.location.request.region.contains(pointer.request.pixel) else { return nil }
        return reading.color(at: pointer.request.pixel)?.hex(includingPrefix: settings.includesHexPrefix)
    }

    func draw(in bounds: CGRect) {
        if let pointer, let reading, let previewHex {
            let capturedStatus = status?.point == pointer.point ? status?.text : nil
            drawMagnifier(reading, location: pointer, label: capturedStatus ?? previewHex, bounds: bounds)
            if capturedStatus != nil { return }
        }
        if let status {
            let label = NSString(string: status.text)
            let attributes = textAttributes
            let size = CGSize(width: label.size(withAttributes: attributes).width + 16, height: 24)
            let card = Self.card(size: size, near: status.point, inside: bounds)
            drawCard(card)
            label.draw(at: CGPoint(x: card.minX + 8, y: card.minY + 4), withAttributes: attributes)
        }
    }

    private var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
    }

    private func drawMagnifier(_ reading: Reading, location: Location, label: String, bounds: CGRect) {
        let patch = reading.location.request.region
        let zoom: CGFloat = 7
        let imageSize = CGSize(width: patch.width * zoom, height: patch.height * zoom)
        let attributes = textAttributes
        let text = NSString(string: label)
        let size = CGSize(width: max(imageSize.width, text.size(withAttributes: attributes).width) + 12,
                          height: imageSize.height + 30)
        let card = Self.card(size: size, near: location.point, inside: bounds)
        drawCard(card)
        let imageRect = CGRect(x: card.midX - imageSize.width / 2, y: card.minY + 6, width: imageSize.width, height: imageSize.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: reading.image, size: patch.size).draw(in: imageRect, from: .zero, operation: .sourceOver,
                                                              fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        let focus = CGRect(x: imageRect.minX + (location.request.pixel.x - patch.minX) * zoom,
                           y: imageRect.minY + (location.request.pixel.y - patch.minY) * zoom, width: zoom, height: zoom)
        let outline = NSBezierPath(rect: focus)
        NSColor.black.setStroke()
        outline.lineWidth = 3
        outline.stroke()
        NSColor.white.setStroke()
        outline.lineWidth = 1
        outline.stroke()
        text.draw(at: CGPoint(x: card.midX - text.size(withAttributes: attributes).width / 2, y: imageRect.maxY + 5), withAttributes: attributes)
    }

    private static func card(size: CGSize, near point: CGPoint, inside bounds: CGRect) -> CGRect {
        let margin: CGFloat = 6, distance: CGFloat = 18
        let proposedX = point.x + distance + size.width <= bounds.maxX - margin ? point.x + distance : point.x - distance - size.width
        let proposedY = point.y + distance + size.height <= bounds.maxY - margin ? point.y + distance : point.y - distance - size.height
        return CGRect(x: max(bounds.minX + margin, min(proposedX, bounds.maxX - size.width - margin)),
                      y: max(bounds.minY + margin, min(proposedY, bounds.maxY - size.height - margin)),
                      width: size.width, height: size.height)
    }

    private func drawCard(_ card: CGRect) {
        NSColor.black.withAlphaComponent(0.86).setFill()
        NSBezierPath(roundedRect: card, xRadius: 7, yRadius: 7).fill()
    }
}
