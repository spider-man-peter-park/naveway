import CodexMeterCore
import Foundation

struct ProviderRefreshPolicy {
    let provider: AssistantProvider
    let optedIn: Bool
    let visible: Bool

    var permitsRefresh: Bool { provider != .codex && optedIn && visible }
}

@MainActor
@Observable
final class ProviderMetricsModel {
    static let shared = ProviderMetricsModel()
    static let supported: [AssistantProvider] = [.cursor, .deepseekHarness]

    private(set) var selected: AssistantProvider
    private(set) var readiness: [AssistantProvider: ProviderUsageResult] = [:]
    private var automatic: [AssistantProvider: Bool] = [:]
    private var intervals: [AssistantProvider: Int] = [:]
    private var inserted: Set<AssistantProvider> = []
    private var workspaceVisible = false
    private var projectionVisible = false
    private let defaults: UserDefaults
    private let readUsage: @Sendable (AssistantProvider) async -> ProviderUsageResult
    @ObservationIgnored private var requests: [AssistantProvider: Task<Void, Never>] = [:]
    @ObservationIgnored private var workers: [AssistantProvider: Task<Void, Never>] = [:]

    init(defaults: UserDefaults = .standard,
         readUsage: (@Sendable (AssistantProvider) async -> ProviderUsageResult)? = nil) {
        self.defaults = defaults
        selected = defaults.string(forKey: "metrics.provider.selected").flatMap(AssistantProvider.init(rawValue:)) ?? .codex
        if let readUsage {
            self.readUsage = readUsage
        } else {
            let cursor = CursorUsageReader()
            let deepSeek = DeepSeekHarnessUsageReader()
            self.readUsage = { provider in
                switch provider {
                case .cursor: await cursor.readUsage()
                case .deepseekHarness: await deepSeek.readUsage()
                case .codex: ProviderUsageResult(provider: .codex, status: .unsupported, message: "")
                }
            }
        }
        for provider in Self.supported {
            automatic[provider] = defaults.object(forKey: key(provider, "automatic")) as? Bool ?? (provider == .deepseekHarness)
            let interval = defaults.object(forKey: key(provider, "interval")) as? Int
                ?? (provider == .cursor ? 180 : 15)
            intervals[provider] = clampedInterval(interval, for: provider)
            if defaults.bool(forKey: key(provider, "item")) { inserted.insert(provider) }
        }
    }

    func select(_ provider: AssistantProvider) {
        selected = provider
        defaults.set(provider.rawValue, forKey: "metrics.provider.selected")
        start()
    }

    func setWorkspaceVisible(_ visible: Bool) {
        workspaceVisible = visible
        start()
    }

    func setProjectionVisible(_ visible: Bool) {
        guard projectionVisible != visible else { return }
        projectionVisible = visible
        start()
    }

    func isInserted(_ provider: AssistantProvider) -> Bool { inserted.contains(provider) }

    func setInserted(_ provider: AssistantProvider, _ value: Bool) {
        guard provider != .codex else { return }
        if value { inserted.insert(provider) }
        else { inserted.remove(provider) }
        defaults.set(value, forKey: key(provider, "item"))
        start()
    }

    func autoRefresh(_ provider: AssistantProvider) -> Bool { automatic[provider] == true }

    func setAutoRefresh(_ provider: AssistantProvider, _ value: Bool) {
        guard provider != .codex else { return }
        automatic[provider] = value
        defaults.set(value, forKey: key(provider, "automatic"))
        start()
    }

    func interval(_ provider: AssistantProvider) -> Int {
        intervals[provider] ?? (provider == .cursor ? 180 : 15)
    }

    func setInterval(_ provider: AssistantProvider, _ value: Int) {
        guard provider != .codex else { return }
        let value = clampedInterval(value, for: provider)
        intervals[provider] = value
        defaults.set(value, forKey: key(provider, "interval"))
        workers.removeValue(forKey: provider)?.cancel()
        start()
    }

    func item(_ provider: AssistantProvider) -> MenuBarItem {
        let result = readiness[provider]
            ?? ProviderUsageResult(provider: provider, status: .notFound, message: "")
        return MenuBarFormatter.providerItem(result, autoRefresh: autoRefresh(provider))
    }

    func start() {
        for provider in Self.supported {
            let visible = ((workspaceVisible || projectionVisible) && selected == provider) || isInserted(provider)
            let policy = ProviderRefreshPolicy(provider: provider, optedIn: autoRefresh(provider), visible: visible)
            if policy.permitsRefresh {
                if workers[provider] == nil {
                    workers[provider] = Task { [weak self] in
                        while !Task.isCancelled, let delay = self?.interval(provider) {
                            await self?.refresh(provider)
                            try? await Task.sleep(for: .seconds(delay))
                        }
                    }
                }
            } else {
                workers.removeValue(forKey: provider)?.cancel()
            }
        }
    }

    func refresh(_ provider: AssistantProvider) async {
        guard provider != .codex, !Task.isCancelled else { return }
        if let existing = requests[provider] { await existing.value; return }
        let previous = readiness[provider]
        readiness[provider] = ProviderUsageResult(provider: provider, status: .loading,
                                                  snapshot: previous?.snapshot, message: "")
        let pending = Task { [weak self, readUsage] in
            let result = await readUsage(provider)
            guard let self else { return }
            let expectedScope = provider == .cursor ? ProviderUsageScope.accountPeriod : .localSessions
            if result.provider != provider || result.snapshot.map({ $0.provider != provider || $0.scope != expectedScope }) == true {
                self.readiness[provider] = ProviderUsageResult(provider: provider, status: .unsupported,
                                                              message: "Returned usage does not match this provider.")
            } else {
                self.readiness[provider] = result
            }
            self.requests[provider] = nil
        }
        requests[provider] = pending
        await pending.value
    }

    private func clampedInterval(_ interval: Int, for provider: AssistantProvider) -> Int {
        provider == .cursor ? min(3600, max(60, interval)) : min(300, max(5, interval))
    }

    private func key(_ provider: AssistantProvider, _ field: String) -> String {
        "metrics.provider." + provider.rawValue + "." + field
    }
}
