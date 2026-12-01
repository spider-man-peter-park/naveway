import AppKit

struct ProjectionPlacement: Codable, Equatable {
    var display: String
    var horizontal: Double
    var vertical: Double

    init(display: String, orb: CGRect, screen: CGRect) {
        self.display = display
        horizontal = (orb.midX - screen.minX) / max(1, screen.width)
        vertical = (orb.midY - screen.minY) / max(1, screen.height)
    }

    func frame(on screen: CGRect) -> CGRect {
        let side = FloatingHUDGeometry.orbSize
        let point = CGRect(x: screen.minX + horizontal * screen.width - side / 2,
                           y: screen.minY + vertical * screen.height - side / 2, width: side, height: side)
        return FloatingHUDGeometry.snappedOrb(point, on: screen)
    }

    static func identifier(_ screen: NSScreen) -> String {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return screen.localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
