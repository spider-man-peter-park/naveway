import AppKit

/// The orb belongs to every Space. Its menu and unfinished drag belong only to the current one.
@MainActor
final class ProjectionSession: NSObject {
    enum Change: Equatable {
        case suspend, resume, reposition, motion, terminate
    }

    private enum Pause {
        case hidden, sleeping, screensOff, inactive, locked
    }

    private let centers: MetricMenuNotifications
    private var pauses: Set<Pause> = []
    private var receive: ((Change) -> Void)?
    var suspended: Bool { !pauses.isEmpty }

    init(centers: MetricMenuNotifications) {
        self.centers = centers
        super.init()
    }

    func start(desktop: DesktopSession, hidden: Bool, receive: @escaping (Change) -> Void) {
        guard self.receive == nil else { return }
        self.receive = receive
        if hidden { pauses.insert(.hidden) }
        if desktop.screenLocked { pauses.insert(.locked) }
        if !desktop.onConsole { pauses.insert(.inactive) }
        observe(centers.application, [
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSApplication.didChangeScreenParametersNotification, NSApplication.willTerminateNotification
        ])
        observe(centers.workspace, [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        ])
        observe(centers.session, [MetricMenuNotifications.screenLock, MetricMenuNotifications.screenUnlock])
    }

    func stop() {
        receive = nil
        for center in [centers.application, centers.workspace, centers.session] {
            center.removeObserver(self)
        }
        pauses.removeAll()
    }

    private func observe(_ center: NotificationCenter, _ names: [Notification.Name]) {
        for name in names {
            if let distributed = center as? DistributedNotificationCenter {
                distributed.addObserver(self, selector: #selector(changed), name: name,
                                        object: nil, suspensionBehavior: .deliverImmediately)
            } else {
                center.addObserver(self, selector: #selector(changed), name: name, object: nil)
            }
        }
    }

    // AppKit runs a nested event loop for a contextual menu. A queued task can
    // remain pending until that menu ends, so interrupt tracking synchronously.
    @objc private func changed(_ notification: Notification) {
        guard let receive else { return }
        let wasSuspended = suspended
        switch notification.name {
        case NSApplication.didHideNotification: pauses.insert(.hidden)
        case NSApplication.didUnhideNotification: pauses.remove(.hidden)
        case NSWorkspace.willSleepNotification: pauses.insert(.sleeping)
        case NSWorkspace.didWakeNotification: pauses.remove(.sleeping)
        case NSWorkspace.screensDidSleepNotification: pauses.insert(.screensOff)
        case NSWorkspace.screensDidWakeNotification: pauses.remove(.screensOff)
        case NSWorkspace.sessionDidResignActiveNotification: pauses.insert(.inactive)
        case NSWorkspace.sessionDidBecomeActiveNotification: pauses.remove(.inactive)
        case MetricMenuNotifications.screenLock: pauses.insert(.locked)
        case MetricMenuNotifications.screenUnlock: pauses.remove(.locked)
        case NSApplication.willTerminateNotification:
            receive(.terminate)
            return
        case NSWorkspace.activeSpaceDidChangeNotification, NSApplication.didChangeScreenParametersNotification:
            if !suspended { receive(.reposition) }
            return
        case NSWorkspace.accessibilityDisplayOptionsDidChangeNotification:
            if !suspended { receive(.motion) }
            return
        default: return
        }
        if wasSuspended != suspended { receive(suspended ? .suspend : .resume) }
    }
}
