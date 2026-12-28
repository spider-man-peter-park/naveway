import AppKit

/// A closed set of frames for checking an isolated window, including two fixed edges.
enum ScrollCheckPattern: UInt8 {
    case first, below, above, stitched

    static let step: CGFloat = 24
    static let edge: CGFloat = 10
    var size: CGSize {
        let panel = CaptureCheckPanel.back.rect
        return CGSize(width: panel.width, height: panel.height + (self == .stitched ? 2 * Self.step : 0))
    }

    func panel(at point: CGPoint) -> CaptureCheckPanel {
        if point.y < Self.edge { return .back }
        if point.y >= size.height - Self.edge { return .front }
        let offset: CGFloat = switch self {
        case .first: Self.step
        case .below: 2 * Self.step
        case .above, .stitched: 0
        }
        // A different sequence per column makes both direction and overlap observable.
        let row = Int(point.y + offset - Self.edge) + 1
        let column = Int(point.x / 16) + 1
        let value = (row * 109 + column * 97 + row * column * 13) % 257
        return value < 85 ? .cover : value < 170 ? .back : .front
    }
}

final class ScrollCheckView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    var pattern = ScrollCheckPattern.first {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        for y in 0..<Int(bounds.height) {
            for x in stride(from: 0, to: Int(bounds.width), by: 16) {
                let (r, g, b) = pattern.panel(at: CGPoint(x: x, y: y)).rgb
                NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1).setFill()
                NSRect(x: x, y: y, width: 16, height: 1).fill()
            }
        }
    }
}
