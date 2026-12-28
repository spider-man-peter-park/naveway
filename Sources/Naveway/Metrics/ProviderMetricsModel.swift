import CodexMeterCore
import Foundation

extension ProviderUsageResult {
    func displaySnapshot(for source: AssistantProvider, at date: Date = .now) -> ProviderUsageSnapshot? {
        guard status == .ready || status == .loading, provider == source,
              let snapshot, snapshot.provider == source else { return nil }
        switch source {
        case .cursor:
            guard snapshot.scope == .accountPeriod, snapshot.periodStart.map({ $0 <= date }) ?? true,
                  snapshot.resetAt.map({ $0 > date }) ?? true else { return nil }
        case .deepseekHarness:
            guard snapshot.scope == .localSessions else { return nil }
        case .codex: return nil
        }
        return snapshot
    }
}

struct CursorAllowance {
    let used: String?
    let remaining: String?
    let cost: String?
    let limit: String?

    init(_ snapshot: ProviderUsageSnapshot?, locale: Locale) {
        func dollars(_ value: Double?) -> String? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value.formatted(.currency(code: "USD").locale(locale))
        }
        cost = dollars(snapshot?.costUSD)
        limit = dollars(snapshot?.limitUSD)
        guard let percent = snapshot?.usedPercent, (0...100).contains(percent) else {
            used = nil
            remaining = nil
            return
        }
        // Round once so that both sides agree, without implying an empty or full allowance.
        let tenths = Int((percent * 10).rounded())
        func label(_ value: Int) -> String {
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1)).locale(locale)
            if value == 0 && percent > 0 && percent < 100 { return "<" + 0.1.formatted(format) + "%" }
            if value == 1000 && percent > 0 && percent < 100 { return ">" + 99.9.formatted(format) + "%" }
            return (Double(value) / 10).formatted(format) + "%"
        }
        used = label(tenths)
        remaining = label(1000 - tenths)
    }
}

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
    private static let expiredCursorPeriod = "The last Cursor allowance period ended. Refresh to check the current period."

    private(set) var selected: AssistantProvider
    private(set) var workspaceSection = UsageSection.overview
    private(set) var readiness: [AssistantProvider: ProviderUsageResult] = [:]
    private var automatic: [AssistantProvider: Bool] = [:]
    private var intervals: [AssistantProvider: Int] = [:]
    private var inserted: Set<AssistantProvider> = []
    private var workspaceVisible = false
    private var projectionVisible = false
    private var sleeping = false
    private var pathAvailable: Bool?
    private let defaults: UserDefaults
    private let readUsage: @Sendable (AssistantProvider) async -> ProviderUsageResult
    @ObservationIgnored var recoveryStateDidChange: (() -> Void)?
    @ObservationIgnored private let requests: [AssistantProvider: UsageRefreshRead<ProviderUsageResult>]
    @ObservationIgnored private var workers: [AssistantProvider: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastRead: [AssistantProvider: Date] = [:]
    @ObservationIgnored private var cursorPeriodCheck: (any DispatchSourceTimer)?

    init(defaults: UserDefaults = .standard,
         readUsage: (@Sendable (AssistantProvider) async -> ProviderUsageResult)? = nil) {
        self.defaults = defaults
        requests = Dictionary(uniqueKeysWithValues: Self.supported.map { ($0, UsageRefreshRead<ProviderUsageResult>()) })
        selected = defaults.string(forKey: "metrics.provider.selected").flatMap(AssistantProvider.init(rawValue:)) ?? .codex
        if let readUsage {
            self.readUsage = readUsage
        } else {
            let deepSeek = DeepSeekHarnessUsageReader()
            self.readUsage = { provider in
                switch provider {
                case .cursor: await CursorUsageWorker.read()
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
        if provider != selected && workspaceSection != .settings { workspaceSection = .overview }
        selected = provider
        defaults.set(provider.rawValue, forKey: "metrics.provider.selected")
        start()
    }

    func showUsageSection(_ section: UsageSection) {
        guard UsageSection.choices(for: selected).contains(section) else { return }
        workspaceSection = section
    }

    func openUsage(_ target: UsageTarget) {
        if selected != target.provider { select(target.provider) }
        showUsageSection(target.section)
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
        guard provider != .codex, isInserted(provider) != value else { return }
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

    func item(_ provider: AssistantProvider, language: AppLanguage = L10n.language) -> MenuBarItem {
        let result = readiness[provider]
            ?? ProviderUsageResult(provider: provider, status: .notFound, message: "")
        let appLanguage = NavewayLanguage(rawValue: language.resolvedCode()) ?? .english
        let presentation = ProviderUsageResult(provider: provider, status: result.status,
                                               snapshot: result.displaySnapshot(for: provider),
                                               message: NavewayPreferences.text(result.message, in: appLanguage))
        return L10n.$languageOverride.withValue(language) {
            MenuBarFormatter.providerItem(presentation, autoRefresh: autoRefresh(provider))
        }
    }

    private func hasAutomaticDemand(_ provider: AssistantProvider) -> Bool {
        let visible = ((workspaceVisible || projectionVisible) && selected == provider) || isInserted(provider)
        return ProviderRefreshPolicy(provider: provider, optedIn: autoRefresh(provider), visible: visible).permitsRefresh
    }

    func permitsAutomaticRefresh(_ provider: AssistantProvider) -> Bool {
        !sleeping && (provider != .cursor || pathAvailable != false) && hasAutomaticDemand(provider)
    }

    func start(resuming: Bool = false) {
        recoveryStateDidChange?()
        guard !sleeping else { return }
        for provider in Self.supported {
            if permitsAutomaticRefresh(provider) {
                if workers[provider] == nil {
                    workers[provider] = Task { [weak self] in
                        if resuming, let delay = self?.interval(provider) {
                            try? await Task.sleep(for: .seconds(delay))
                        }
                        while !Task.isCancelled, let delay = self?.interval(provider) {
                            if self?.permitsAutomaticRefresh(provider) == true { await self?.refresh(provider) }
                            try? await Task.sleep(for: .seconds(delay))
                        }
                    }
                }
            } else {
                workers.removeValue(forKey: provider)?.cancel()
            }
        }
    }

    func setNetworkAvailable(_ available: Bool?) {
        guard pathAvailable != available else { return }
        let recovered = pathAvailable == false && available == true
        pathAvailable = available
        if available == false {
            workers.removeValue(forKey: .cursor)?.cancel()
            recoveryStateDidChange?()
        } else if recovered {
            start(resuming: true)
        }
    }

    func systemWillSleep() {
        sleeping = true
        workers.values.forEach { $0.cancel() }
        workers.removeAll()
        requests.values.forEach { $0.cancelAll() }
    }

    func systemDidWake() {
        guard sleeping else { return }
        sleeping = false
        publish(readiness[.cursor], for: .cursor)
        start(resuming: true)
    }

    func refreshAfterRecovery(_ provider: AssistantProvider, requestedAt: Date) async {
        guard permitsAutomaticRefresh(provider), (lastRead[provider] ?? .distantPast) < requestedAt else { return }
        await refresh(provider)
    }

    func refresh(_ provider: AssistantProvider) async {
        guard let request = requests[provider], !Task.isCancelled, !sleeping else { return }
        var previous: ProviderUsageResult?
        _ = try? await request.read(started: {
            // Snapshot after any abandoned read has restored the last result.
            previous = readiness[provider]
            publish(ProviderUsageResult(provider: provider, status: .loading,
                                        snapshot: previous?.snapshot, message: ""), for: provider)
        }, operation: { [weak self, readUsage] in
            self?.lastRead[provider] = Date()
            return await readUsage(provider)
        }, finished: { [weak self] outcome in
            guard let self else { return }
            guard case .success(let result) = outcome else {
                publish(previous, for: provider)
                return
            }
            let expectedScope = provider == .cursor ? ProviderUsageScope.accountPeriod : .localSessions
            if result.provider != provider || result.snapshot.map({ $0.provider != provider || $0.scope != expectedScope }) == true {
                publish(ProviderUsageResult(provider: provider, status: .unsupported,
                                            message: "Returned usage does not match this provider."), for: provider)
            } else {
                publish(result, for: provider)
            }
        })
    }

    private func publish(_ result: ProviderUsageResult?, for provider: AssistantProvider) {
        guard provider == .cursor else {
            readiness[provider] = result
            return
        }
        cursorPeriodCheck?.cancel()
        cursorPeriodCheck = nil
        guard let result, let resetAt = result.snapshot?.resetAt else {
            readiness[provider] = result
            return
        }
        let remaining = resetAt.timeIntervalSinceNow
        guard remaining > 0 else {
            let status: ProviderConnectionStatus = result.status == .loading ? .loading : .unavailable
            readiness[provider] = ProviderUsageResult(provider: provider, status: status, message: Self.expiredCursorPeriod)
            return
        }
        readiness[provider] = result
        guard remaining.isFinite else { return }
        let deadline = DispatchWallTime.now() + remaining
        guard deadline != .distantFuture else { return }
        let check = DispatchSource.makeTimerSource(queue: .main)
        check.schedule(wallDeadline: deadline)
        check.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.publish(self.readiness[.cursor], for: .cursor)
            }
        }
        cursorPeriodCheck = check
        check.activate()
    }

    private func clampedInterval(_ interval: Int, for provider: AssistantProvider) -> Int {
        provider == .cursor ? min(3600, max(60, interval)) : min(300, max(5, interval))
    }

    private func key(_ provider: AssistantProvider, _ field: String) -> String {
        "metrics.provider." + provider.rawValue + "." + field
    }
}
