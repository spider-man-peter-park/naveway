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
final class UsageRefreshRecovery {
    static let shared = UsageRefreshRecovery(codex: .shared, providers: .shared)

    private let codex: CodexMetricsModel
    private let providers: ProviderMetricsModel
    private let center: NotificationCenter
    private let debounce: Duration
    private var observers: [NSObjectProtocol] = []
    private var terminationObserver: NSObjectProtocol?
    private var monitor: NWPathMonitor?
    private var events = RecoveryEventPolicy()

    // Local scans must survive an account opt-out and never wait for account backoff.
    private enum Target: Hashable {
        case codexLocal
        case codexAccount
        case provider(AssistantProvider)
    }

    private var pending: [Target: Task<Void, Never>] = [:]

    init(codex: CodexMetricsModel, providers: ProviderMetricsModel,
         center: NotificationCenter = NSWorkspace.shared.notificationCenter, debounce: Duration = .seconds(3)) {
        self.codex = codex
        self.providers = providers
        self.center = center
        self.debounce = debounce
        codex.recoveryStateDidChange = { [weak self] in self?.reconcilePending() }
        providers.recoveryStateDidChange = { [weak self] in self?.reconcilePending() }
    }

    func start() {
        guard monitor == nil else { return }
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                               queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemWillSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                               queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemDidWake() }
            }
        ]
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                      object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        let watcher = NWPathMonitor()
        monitor = watcher
        watcher.pathUpdateHandler = { [weak self, weak watcher] route in
            let available = route.status == .satisfied
            Task { @MainActor [weak self, weak watcher] in
                guard let self, let watcher, self.monitor === watcher else { return }
                self.networkPathChanged(available: available)
            }
        }
        watcher.start(queue: DispatchQueue(label: "Naveway.UsagePath", qos: .utility))
    }

    func systemWillSleep() {
        events.willSleep()
        cancelPending()
        codex.systemWillSleep()
        providers.systemWillSleep()
    }

    func systemDidWake() {
        let canRefresh = events.didWake()
        codex.systemDidWake()
        providers.systemDidWake()
        if canRefresh { requestRecovery() }
    }

    func networkPathChanged(available: Bool) {
        let recovered = events.pathChanged(available: available)
        codex.setNetworkAvailable(available)
        providers.setNetworkAvailable(available)
        if !available { cancelPending() }
        if recovered { requestRecovery() }
    }

    private func requestRecovery() {
        let source = providers.selected
        let targets: [Target] = source == .codex ? [.codexLocal, .codexAccount] : [.provider(source)]
        let requestedAt = Date()
        for target in targets where pending[target] == nil && permitsRecovery(target) {
            pending[target] = Task { [weak self, debounce, codex, providers] in
                defer { if !Task.isCancelled { self?.pending[target] = nil } }
                do { try await Task.sleep(for: debounce) } catch { return }
                guard !Task.isCancelled, self?.permitsRecovery(target) == true else { return }
                switch target {
                case .codexLocal:
                    await codex.refreshLocalAfterRecovery(requestedAt: requestedAt)
                case .codexAccount:
                    await codex.refreshAccountAfterRecovery(requestedAt: requestedAt)
                case .provider(let source):
                    await providers.refreshAfterRecovery(source, requestedAt: requestedAt)
                }
            }
        }
    }

    private func permitsRecovery(_ target: Target) -> Bool {
        guard !events.sleeping, events.pathAvailable != false else { return false }
        switch target {
        case .codexLocal: return providers.selected == .codex && codex.permitsLocalRefresh
        case .codexAccount: return providers.selected == .codex && codex.permitsAccountRecovery
        case .provider(let source): return providers.selected == source && providers.permitsAutomaticRefresh(source)
        }
    }

    private func reconcilePending() {
        for target in pending.keys where !permitsRecovery(target) {
            pending.removeValue(forKey: target)?.cancel()
        }
    }

    private func cancelPending() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
    }

    func stop() {
        cancelPending()
        monitor?.cancel()
        monitor = nil
        observers.forEach(center.removeObserver)
        observers.removeAll()
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
        events = RecoveryEventPolicy()
        codex.setNetworkAvailable(nil)
        providers.setNetworkAvailable(nil)
    }

    deinit {
        for task in pending.values { task.cancel() }
        monitor?.cancel()
        observers.forEach(center.removeObserver)
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
    }
}
