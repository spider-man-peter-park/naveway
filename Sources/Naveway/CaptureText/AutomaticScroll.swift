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

    static func frontWindow(at point: CGPoint) -> Self? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for entry in windows {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let info = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: info as CFDictionary), rect.contains(point),
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let id = entry[kCGWindowNumber as String] as? UInt32 else { continue }
            guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
            return Self(pid: pid, windowID: id, point: point)
        }
        return nil
    }

    func sendStep(mode: LiveScrollMode, viewport: CGSize) throws {
        guard Self.frontWindow(at: point) == self else { throw Failure.changed }
        let horizontal = mode == .right
        let step = Int32(max(1, min(96, (horizontal ? viewport.width : viewport.height) * 0.25)))
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: horizontal ? 0 : -step, wheel2: horizontal ? -step : 0, wheel3: 0)
        else { throw Failure.unavailable }
        wheel.location = point
        wheel.postToPid(pid)
    }

    enum Failure: LocalizedError {
        case permission, unavailable, changed
        var errorDescription: String? {
            switch self {
            case .permission: return "Allow Accessibility for Naveway to scroll automatically, or choose manual scrolling."
            case .unavailable: return "Choose a scrollable area over another app's window."
            case .changed: return "The window at the center of the selection changed. Earlier frames were kept."
            }
        }
    }
}
