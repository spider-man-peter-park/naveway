import ApplicationServices
import Foundation

struct AutomaticScrollTarget: Equatable {
    let pid: pid_t
    let windowID: CGWindowID
    let point: CGPoint

    static func point(for region: CGRect, displayBounds: CGRect) -> CGPoint? {
        guard displayBounds.width > 0, displayBounds.height > 0, !region.isEmpty,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(region) else { return nil }
        return CGPoint(x: displayBounds.minX + displayBounds.width * region.midX,
                       y: displayBounds.minY + displayBounds.height * region.midY)
    }
}
