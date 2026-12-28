import AppKit

@MainActor
enum PanelDismissal {
    static func isOutside(_ target: NSWindow, panel: NSWindow) -> Bool {
        guard panel.attachedSheet == nil, target.level.rawValue < NSWindow.Level.popUpMenu.rawValue else { return false }
        var current: NSWindow? = target
        while let window = current {
            if window === panel { return false }
            current = window.parent
        }
        return true
    }

    static func shouldDismiss(for event: NSEvent, openedAt: TimeInterval, frame: CGRect,
                              localTarget: NSWindow? = nil, anchor: CGRect? = nil) -> Bool {
        // The pointer can move after a press, and a queued event may belong to an earlier presentation.
        if event.timestamp > 0 && event.timestamp <= openedAt { return false }
        let point = localTarget?.convertPoint(toScreen: event.locationInWindow)
            ?? event.cgEvent?.unflippedLocation ?? event.locationInWindow
        return !frame.contains(point) && anchor?.contains(point) != true
    }
}
