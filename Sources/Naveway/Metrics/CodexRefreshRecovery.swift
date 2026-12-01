import AppKit
import CodexMeterCore
import Network

struct CodexAutomaticRefreshPolicy {
    var optedIn: Bool
    var hasDemand: Bool
    var sleeping: Bool
    var pathAvailable: Bool?

    var permitsAccountRead: Bool { optedIn && hasDemand && !sleeping && pathAvailable != false }
}

@MainActor
final class CodexRefreshRecovery {
    private let center = NSWorkspace.shared.notificationCenter
    private var observers: [NSObjectProtocol] = []
    private var monitor: NWPathMonitor?
    private var policy = RecoveryEventPolicy()
    private let willSleep: () -> Void
    private let didWake: (Bool) -> Void
    private let reconnected: () -> Void

    var pathAvailable: Bool? { policy.pathAvailable }

    init(willSleep: @escaping () -> Void, didWake: @escaping (Bool) -> Void,
         reconnected: @escaping () -> Void) {
        self.willSleep = willSleep
        self.didWake = didWake
        self.reconnected = reconnected
    }

    func observe(wake: Bool, path: Bool) {
        if wake, observers.isEmpty {
            observers = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                   queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.policy.willSleep()
                        self?.willSleep()
                    }
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                   queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.didWake(self.policy.didWake())
                    }
                }
            ]
        } else if !wake {
            observers.forEach(center.removeObserver)
            observers.removeAll()
        }

        if path, monitor == nil {
            // A new watcher establishes its baseline on the first callback.
            let sleeping = policy.sleeping
            policy = RecoveryEventPolicy()
            if sleeping { policy.willSleep() }
            let watcher = NWPathMonitor()
            monitor = watcher
            watcher.pathUpdateHandler = { [weak self, weak watcher] route in
                let available = route.status == .satisfied
                Task { @MainActor [weak self, weak watcher] in
                    guard let self, let watcher, self.monitor === watcher else { return }
                    if self.policy.pathChanged(available: available) { self.reconnected() }
                }
            }
            watcher.start(queue: DispatchQueue(label: "Naveway.CodexPath"))
        } else if !path {
            monitor?.cancel()
            monitor = nil
        }
        if !wake, !path { policy = RecoveryEventPolicy() }
    }

    deinit {
        observers.forEach(center.removeObserver)
        monitor?.cancel()
    }
}
