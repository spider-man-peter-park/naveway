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
    @ObservedObject var pin: FloatingPin
    let image: NSImage

    func makeNSView(context: Context) -> Canvas { Canvas(pin: pin, image: image) }
    func updateNSView(_ view: Canvas, context: Context) { view.needsDisplay = true; view.window?.invalidateCursorRects(for: view) }

    final class Canvas: NSView {
        let pin: FloatingPin
        let image: NSImage
        private var start: CGPoint?
        private var last: CGPoint?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        init(pin: FloatingPin, image: NSImage) {
            self.pin = pin; self.image = image
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(pin.title)
        }
        required init?(coder: NSCoder) { nil }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: pin.selectingRegion ? .crosshair : (pin.viewport.zoom > 1 ? .openHand : .arrow))
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.concatenate(pin.viewport.transform(image: image.size, view: bounds.size, angle: pin.angle, flipped: pin.flipped))
            image.draw(in: CGRect(origin: .zero, size: image.size), from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
            context.restoreGState()
            if pin.selectingRegion, let start, let last {
                let rect = selection(start, last)
                NSColor.selectedControlColor.withAlphaComponent(0.18).setFill(); rect.fill()
                NSColor.selectedControlColor.setStroke(); NSBezierPath(rect: rect).stroke()
            }
        }
        private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        private func selection(_ a: CGPoint, _ b: CGPoint) -> CGRect {
            CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
        }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            start = local(event); last = start
        }
        override func mouseDragged(with event: NSEvent) {
            let point = local(event)
            if !pin.selectingRegion, let last {
                pin.viewport.pan(by: .init(width: point.x-last.x, height: point.y-last.y), image: image.size, view: bounds.size, angle: pin.angle)
            }
            last = point; needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            let point = local(event)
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
            pin.selectingRegion = false; start = nil; last = nil; needsDisplay = true
        }
        override func magnify(with event: NSEvent) {
            pin.viewport.magnify(by: 1 + event.magnification, at: local(event), image: image.size, view: bounds.size, angle: pin.angle)
        }
        override func scrollWheel(with event: NSEvent) {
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
