import AppKit
import SwiftUI

struct PinViewport: Equatable {
    private(set) var zoom: CGFloat = 1
    private(set) var offset: CGSize = .zero

    private func fitted(_ image: CGSize, _ view: CGSize, _ angle: Int) -> (scale: CGFloat, width: CGFloat, height: CGFloat) {
        let sideways = angle % 180 != 0
        let width = sideways ? image.height : image.width, height = sideways ? image.width : image.height
        guard width > 0, height > 0, view.width > 0, view.height > 0 else { return (0, 0, 0) }
        let scale = min(view.width / width, view.height / height) * zoom
        return (scale, width * scale, height * scale)
    }

    func displayedScale(image: CGSize, view: CGSize, angle: Int) -> CGFloat {
        fitted(image, view, angle).scale
    }

    private func constrained(_ value: CGSize, _ view: CGSize, _ width: CGFloat, _ height: CGFloat) -> CGSize {
        let x = max(0, (width - view.width) / 2), y = max(0, (height - view.height) / 2)
        return CGSize(width: min(x, max(-x, value.width)), height: min(y, max(-y, value.height)))
    }

    func transform(image: CGSize, view: CGSize, angle: Int, flipped: Bool) -> CGAffineTransform {
        let fit = fitted(image, view, angle)
        let offset = constrained(self.offset, view, fit.width, fit.height)
        let quarter = ((angle / 90) % 4 + 4) % 4
        let co: CGFloat = [1,0,-1,0][quarter], si: CGFloat = [0,1,0,-1][quarter]
        let xScale = flipped ? -fit.scale : fit.scale
        let a = co * xScale, b = si * xScale, c = -si * fit.scale, d = co * fit.scale
        return CGAffineTransform(a: a, b: b, c: c, d: d,
            tx: view.width / 2 + offset.width - (a * image.width + c * image.height) / 2,
            ty: view.height / 2 + offset.height - (b * image.width + d * image.height) / 2)
    }

    mutating func pan(by delta: CGSize, image: CGSize, view: CGSize, angle: Int) {
        let fit = fitted(image, view, angle)
        let current = constrained(offset, view, fit.width, fit.height)
        offset = constrained(CGSize(width: current.width + delta.width, height: current.height + delta.height),
                             view, fit.width, fit.height)
    }

    mutating func magnify(by factor: CGFloat, at point: CGPoint, image: CGSize, view: CGSize, angle: Int) {
        guard factor.isFinite && factor > 0 else { return }
        let old = fitted(image, view, angle)
        let current = constrained(offset, view, old.width, old.height)
        let before = zoom
        zoom = min(12, max(1, zoom * factor))
        let ratio = zoom / before
        let fit = fitted(image, view, angle)
        offset = constrained(CGSize(width: current.width * ratio + (point.x - view.width / 2) * (1 - ratio),
                                   height: current.height * ratio + (point.y - view.height / 2) * (1 - ratio)),
                             view, fit.width, fit.height)
    }

    func normalizedSelection(_ rect: CGRect, image: CGSize, view: CGSize, angle: Int, flipped: Bool) -> CGRect? {
        guard image.width > 0, image.height > 0, view.width > 0, view.height > 0 else { return nil }
        let inverse = transform(image: image, view: view, angle: angle, flipped: flipped).inverted()
        let selection = rect.standardized.applying(inverse).intersection(CGRect(origin: .zero, size: image))
        guard !selection.isNull, selection.width > 0, selection.height > 0 else { return nil }
        return CGRect(x: selection.minX / image.width, y: selection.minY / image.height,
                      width: selection.width / image.width, height: selection.height / image.height)
    }
}

struct PinCanvas: NSViewRepresentable {
    @AppStorage(PinAppearance.gridKey) private var showsGrid = false
    @ObservedObject var pin: FloatingPin
    let image: NSImage

    func makeNSView(context: Context) -> Canvas { Canvas(pin: pin, image: image) }
    func updateNSView(_ view: Canvas, context: Context) {
        view.showsGrid = showsGrid
        view.updateImage(image)
        view.updateTextAccessibility()
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }

    final class Canvas: NSView {
        let pin: FloatingPin
        private(set) var image: NSImage
        var showsGrid = false
        private var start: CGPoint?
        private var last: CGPoint?
        private var textAnchor: Int?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        init(pin: FloatingPin, image: NSImage) {
            self.pin = pin; self.image = image
            super.init(frame: .zero)
            pin.onGIFFrame = { [weak self] in self?.needsDisplay = true }
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(pin.title)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.initialFirstResponder = self
        }

        func updateImage(_ image: NSImage) {
            guard self.image !== image else { return }
            self.image = image
            setAccessibilityLabel(pin.title)
            start = nil
            last = nil
            textAnchor = nil
        }

        func updateTextAccessibility() {
            let help = pin.imageText == nil ? nil : NavewayPreferences.shared.text("Drag to select image text. Press Command-C to copy and Escape to finish.")
            setAccessibilityHelp(help)
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            if case .ready = pin.imageText { addCursorRect(bounds, cursor: .iBeam); return }
            addCursorRect(bounds, cursor: pin.selectingRegion ? .crosshair : (!pin.isThumbnail && pin.viewport.zoom > 1 ? .openHand : .arrow))
        }
        private var imageTransform: CGAffineTransform {
            let viewport = pin.isThumbnail ? PinViewport() : pin.viewport
            return viewport.transform(image: image.size, view: bounds.size, angle: pin.angle, flipped: pin.flipped)
        }

        private static let lightGrid = grid(base: 0.94, alternate: 0.81)
        private static let darkGrid = grid(base: 0.24, alternate: 0.33)

        private static func grid(base: CGFloat, alternate: CGFloat) -> NSColor {
            let tile = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
                NSColor(white: base, alpha: 1).setFill()
                bounds.fill()
                NSColor(white: alternate, alpha: 1).setFill()
                NSRect(x: 0, y: 0, width: 8, height: 8).fill()
                NSRect(x: 8, y: 8, width: 8, height: 8).fill()
                return true
            }
            return NSColor(patternImage: tile)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let transform = imageTransform
            context.saveGState()
            if showsGrid {
                let area = CGRect(origin: .zero, size: image.size).applying(transform).intersection(dirtyRect)
                if !area.isEmpty {
                    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    (dark ? Self.darkGrid : Self.lightGrid).setFill()
                    area.fill()
                }
            }
            context.concatenate(transform)
            (pin.gifFrameImage ?? image).draw(in: CGRect(origin: .zero, size: image.size), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            context.restoreGState()
            if case .ready(let text, let selection?) = pin.imageText {
                NSColor.selectedTextBackgroundColor.withAlphaComponent(0.42).setFill()
                for index in selection {
                    let rect = PinOCR.displayedBounds(text.fragments[index], image: image.size, transform: transform, clippedTo: bounds)
                    if !rect.isEmpty { rect.fill() }
                }
            }
            if pin.selectingRegion, let start, let last {
                let rect = selection(start, last)
                NSColor.selectedControlColor.withAlphaComponent(0.18).setFill(); rect.fill()
                NSColor.selectedControlColor.setStroke(); NSBezierPath(rect: rect).stroke()
            }
        }
        private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        private func selection(_ a: CGPoint, _ b: CGPoint) -> CGRect {
            // Mouse-up can arrive outside the window. At high zoom the image
            // continues past the canvas, but the OCR selection must stop here.
            let drag = CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
            let visible = drag.intersection(bounds)
            return visible.isNull ? .zero : visible
        }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if pin.imageText != nil {
                start = nil
                last = nil
                textAnchor = textFragment(at: local(event), extending: false)
                pin.setImageTextSelection(textAnchor.map { $0...$0 })
                needsDisplay = true
                return
            }
            textAnchor = nil
            if event.clickCount == 2, pin.handleDoubleClick(at: local(event), view: bounds.size) {
                start = nil; last = nil; needsDisplay = true
                return
            }
            start = local(event); last = start
        }
        override func mouseDragged(with event: NSEvent) {
            guard !pin.isThumbnail else { return }
            let point = local(event)
            if pin.imageText != nil { extendTextSelection(to: point); return }
            if !pin.selectingRegion, let last {
                pin.viewport.pan(by: .init(width: point.x-last.x, height: point.y-last.y), image: image.size, view: bounds.size, angle: pin.angle)
            }
            last = point; needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            let point = local(event)
            if pin.imageText != nil {
                extendTextSelection(to: point)
                textAnchor = nil
                return
            }
            if pin.selectingRegion, let start {
                let rect = selection(start, point)
                if rect.width >= 3, rect.height >= 3,
                   let region = pin.viewport.normalizedSelection(rect, image: image.size, view: bounds.size, angle: pin.angle, flipped: pin.flipped) {
                    pin.recognize(region: region)
                }
            }
            start = nil; last = nil; needsDisplay = true
        }
        override func cancelOperation(_ sender: Any?) {
            pin.endImageTextSelection()
            textAnchor = nil
            pin.selectingRegion = false; start = nil; last = nil; needsDisplay = true
        }

        private func textFragment(at point: CGPoint, extending: Bool) -> Int? {
            guard case .ready(let text, _) = pin.imageText else { return nil }
            return PinOCR.fragment(in: text, at: point, image: image.size, transform: imageTransform, view: bounds, extending: extending)
        }

        private func extendTextSelection(to point: CGPoint) {
            guard let textAnchor, let end = textFragment(at: point, extending: true) else { return }
            pin.setImageTextSelection(min(textAnchor, end)...max(textAnchor, end))
            needsDisplay = true
        }
        override func magnify(with event: NSEvent) {
            guard !pin.isThumbnail else { return }
            pin.viewport.magnify(by: 1 + event.magnification, at: local(event), image: image.size, view: bounds.size, angle: pin.angle)
        }
        override func scrollWheel(with event: NSEvent) {
            guard !pin.isThumbnail else { return }
            if event.modifierFlags.contains(.command) {
                pin.viewport.magnify(by: exp(event.scrollingDeltaY * 0.025), at: local(event), image: image.size, view: bounds.size, angle: pin.angle)
            } else {
                let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                pin.viewport.pan(by: .init(width: event.scrollingDeltaX * multiplier, height: event.scrollingDeltaY * multiplier),
                                 image: image.size, view: bounds.size, angle: pin.angle)
            }
        }
    }
}
