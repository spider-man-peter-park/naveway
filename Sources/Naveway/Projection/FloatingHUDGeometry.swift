// Adapted from CodexMeter (MIT). See Packaging/CodexMeter-LICENSE.txt.
import AppKit

enum FloatingHUDEdge: String, Codable, CaseIterable {
    case left, right, bottom, top
}

enum FloatingHUDGeometry {
    static let orbSize: CGFloat = 68
    static let edgeMargin: CGFloat = 24

    static func screen(for orb: NSRect, among screens: [NSRect], fallback: NSRect) -> NSRect {
        let center = NSPoint(x: orb.midX, y: orb.midY)
        guard center.x.isFinite, center.y.isFinite else { return fallback }
        return screens.first(where: { $0.contains(center) }) ?? fallback
    }

    static func clampedOrb(_ proposed: NSRect, on screen: NSRect) -> NSRect {
        let width = min(orbSize, max(1, screen.width))
        let height = min(orbSize, max(1, screen.height))
        let x = proposed.minX.isFinite ? proposed.minX : screen.maxX - width - edgeMargin
        let y = proposed.minY.isFinite ? proposed.minY : screen.midY - height / 2
        return NSRect(x: min(max(x, screen.minX), screen.maxX - width),
            y: min(max(y, screen.minY), screen.maxY - height), width: width, height: height)
    }

    static func nearestEdge(to orb: NSRect, on screen: NSRect) -> FloatingHUDEdge {
        let distances: [(FloatingHUDEdge, CGFloat)] = [
            (.left, abs(orb.minX - screen.minX)), (.right, abs(screen.maxX - orb.maxX)),
            (.bottom, abs(orb.minY - screen.minY)), (.top, abs(screen.maxY - orb.maxY))
        ]
        return distances.min(by: { $0.1 < $1.1 })?.0 ?? .right
    }

    static func snappedOrb(_ proposed: NSRect, on screen: NSRect, edge: FloatingHUDEdge? = nil) -> NSRect {
        var orb = clampedOrb(proposed, on: screen)
        let marginX = min(edgeMargin, max(0, (screen.width - orb.width) / 2))
        let marginY = min(edgeMargin, max(0, (screen.height - orb.height) / 2))
        let minX = screen.minX + marginX
        let maxX = screen.maxX - marginX - orb.width
        let minY = screen.minY + marginY
        let maxY = screen.maxY - marginY - orb.height
        let edge = edge ?? nearestEdge(to: orb, on: screen)
        orb.origin.x = min(max(orb.minX, minX), maxX)
        orb.origin.y = min(max(orb.minY, minY), maxY)
        switch edge {
        case .left: orb.origin.x = minX
        case .right: orb.origin.x = maxX
        case .bottom: orb.origin.y = minY
        case .top: orb.origin.y = maxY
        }
        return orb
    }

}
