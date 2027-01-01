import CodexMeterCore
import CryptoKit
import Foundation

extension NavewayLanguage {
    var codexMeterLanguage: AppLanguage { AppLanguage(rawValue: identifier()) ?? .english }
}

extension MenuBarItem {
    func localizingResetTime(_ text: (String) -> String) -> MenuBarItem {
        guard quotaCountdown == "now", let range = title.range(of: "now", options: .backwards) else { return self }
        let current = text("Now")
        let description = accessibilityLabel.replacingOccurrences(of: L10n.text(", resets in ") + "now",
                                                                  with: text(", scheduled reset time reached"))
        return MenuBarItem(metric: metric, title: title.replacingCharacters(in: range, with: current),
                           accessibilityLabel: description, symbolName: symbolName, usesGPTLogo: usesGPTLogo,
                           quotaPrimary: quotaPrimary, quotaCountdown: current)
    }
}

struct CodexMetricReadings {
    var logs: LogSnapshot?
    var accountQuota: QuotaSnapshot?
    var quotaWindows: QuotaSnapshot?
    private(set) var fiveHourAvailable: Bool?

    init(fiveHourAvailable: Bool? = nil) {
        self.fiveHourAvailable = fiveHourAvailable
    }

    var lastValidResponse: TPSSample? { responseHistory.last?.sample }
    var resetCreditSnapshot: QuotaSnapshot? { accountQuota ?? logs?.cachedQuota }

    var validResponses: [TPSSample] { responseHistory.map(\.sample) }

    var responseHistory: [TPSHistoryPoint] {
        guard let logs else { return [] }
        let candidates = (logs.latestSample.map { [$0] } ?? []) + logs.recentSamples
        return TPSHistory.points(candidates.filter {
            !$0.id.isEmpty && $0.elapsedSeconds.isFinite && $0.completedAt.timeIntervalSinceReferenceDate.isFinite
        })
    }

    var displayQuota: QuotaSnapshot? {
        let cached = logs?.cachedQuota
        let chosen: QuotaSnapshot?
        if let cached, cached.fiveHour != nil || cached.weekly != nil,
           cached.updatedAt > (quotaWindows?.updatedAt ?? .distantPast) {
            chosen = cached
        } else {
            chosen = quotaWindows
        }
        guard fiveHourAvailable == false, let chosen, chosen.fiveHour != nil else { return chosen }
        // A cached log can update a known window. It cannot restore a window
        // already confirmed absent by a live read.
        guard let weekly = chosen.weekly else { return quotaWindows?.weekly == nil ? nil : quotaWindows }
        return QuotaSnapshot(fiveHour: nil, weekly: weekly, updatedAt: chosen.updatedAt,
                             source: chosen.source, isStale: chosen.isStale, resetCredits: chosen.resetCredits)
    }

    static func confirmedFiveHourAvailability(_ snapshot: QuotaSnapshot) -> Bool? {
        guard snapshot.source == .appServer, !snapshot.isStale,
              snapshot.fiveHour != nil || snapshot.weekly != nil else { return nil }
        return snapshot.fiveHour != nil
    }

    mutating func accept(_ snapshot: QuotaSnapshot) {
        accountQuota = snapshot
        let hasWindows = snapshot.fiveHour != nil || snapshot.weekly != nil
        guard hasWindows else {
            // A credit-only response does not confirm the previous quota windows.
            quotaWindows?.isStale = true
            return
        }
        quotaWindows = snapshot
        if let available = Self.confirmedFiveHourAvailability(snapshot) { fiveHourAvailable = available }
    }
}

@MainActor
@Observable
final class CodexMetricsModel {
    static let shared = CodexMetricsModel()
    static let menuMetrics: [MenuBarMetric] = [.fiveHour, .weekly, .tps, .todayTokens]

    private struct SavedQuota: Codable {
        let latest: QuotaSnapshot
        let previousWindows: QuotaSnapshot?
    }

    private enum AccountFeed { case quota, history }

    @ObservationIgnored private var lastConfirmedWindows: QuotaSnapshot?
    private(set) var readings: CodexMetricReadings
    let detailLayout: DetailLayout
    private(set) var accountInfo: AccountInfoSnapshot?
    private(set) var quotaError: String?
    private(set) var accountError: String?
    private(set) var quotaDiagnosticFailure: DiagnosticFailure?
    private(set) var accountDiagnosticFailure: DiagnosticFailure?
    private(set) var checkingQuota = false
    private(set) var checkingAccount = false
    private(set) var checkingLocal = false
    private(set) var refreshingUsage = false
    private(set) var now = Date()
    private(set) var display: DisplayOptions
    private(set) var refresh: RefreshOptions
    private(set) var automaticRefresh: Bool
    private(set) var automaticLocalRefresh: Bool

    private let home: URL
    private let defaults: UserDefaults
    private let keyPrefix: String
    private let readQuota: @Sendable (URL) async throws -> QuotaSnapshot
    private let readAccountInfo: @Sendable (URL) async throws -> AccountInfoSnapshot
    private let injectedLogPoll: (@Sendable () async -> LogSnapshot)?
    private let checkpoint: URL?
    private var logMonitor: LogMonitor?
    private var workspaceVisible = false
    private var simpleHUDVisible = false
    private var projectionVisible = false
    private var hudVisible: Bool { simpleHUDVisible || projectionVisible }
    private var sleeping = false
    private var pathAvailable: Bool?
    private var quotaGate = RecoveryRefreshGate(minimumInterval: 60, maximumBackoff: 900)
    private var accountGate = RecoveryRefreshGate(minimumInterval: 300, maximumBackoff: 1_800)
    private var lastLogPoll: Date?

    @ObservationIgnored private(set) lazy var reminders = QuotaReminders(home: home, defaults: defaults, readQuota: { [weak self] home in
        guard let self else { throw CancellationError() }
        return try await self.refreshQuota(codexHome: home)
    })
    @ObservationIgnored var recoveryStateDidChange: (() -> Void)?
    @ObservationIgnored private let quotaRequest = UsageRefreshRead<QuotaSnapshot>()
    @ObservationIgnored private let accountRequest = UsageRefreshRead<AccountInfoSnapshot>()
    @ObservationIgnored private let logsRequest = UsageRefreshRead<LogSnapshot>()
    @ObservationIgnored private let usageRequest = UsageRefreshRead<Void>()
    @ObservationIgnored private var displayWorker: Task<Void, Never>?
    @ObservationIgnored private var logsWorker: Task<Void, Never>?
    @ObservationIgnored private var quotaWorker: Task<Void, Never>?
    @ObservationIgnored private var accountWorker: Task<Void, Never>?

    init(home: URL = CodexUsageSections.codexHome,
         defaults: UserDefaults = .standard,
         readQuota: @escaping @Sendable (URL) async throws -> QuotaSnapshot = {
             try await AppServerClient().readQuota(codexHome: $0)
         },
         readAccountInfo: @escaping @Sendable (URL) async throws -> AccountInfoSnapshot = {
             try await AppServerClient().readAccountInfo(codexHome: $0)
         },
         pollLogs: (@Sendable () async -> LogSnapshot)? = nil) {
        let home = home.resolvingSymlinksInPath().standardizedFileURL
        self.home = home
        self.defaults = defaults
        detailLayout = defaults.data(forKey: "detailLayout").flatMap {
            try? JSONDecoder().decode(DetailLayout.self, from: $0)
        } ?? DetailLayout()
        self.readQuota = readQuota
        self.readAccountInfo = readAccountInfo
        let hash = SHA256.hash(data: Data(home.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let keyPrefix = "metrics.codex." + hash + "."
        self.keyPrefix = keyPrefix
        injectedLogPoll = pollLogs
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        checkpoint = support?.appendingPathComponent("Naveway/CodexMetrics/checkpoint-" + hash + ".json")
        let baseline = DisplayOptions(showFiveHour: false, showWeekly: false, showTPS: false, showTodayTokens: false,
                                      showCPU: false, showGPU: false, showRAM: false,
                                      showNetworkUpload: false, showNetworkDownload: false,
                                      quotaLabelStyle: .window, itemStyle: .plain)
        display = defaults.data(forKey: keyPrefix + "display").flatMap {
            try? JSONDecoder().decode(DisplayOptions.self, from: $0)
        } ?? baseline
        refresh = defaults.data(forKey: keyPrefix + "refresh").flatMap {
            try? JSONDecoder().decode(RefreshOptions.self, from: $0)
        } ?? RefreshOptions()
        automaticRefresh = defaults.bool(forKey: keyPrefix + "automatic")
        automaticLocalRefresh = defaults.object(forKey: keyPrefix + "automaticLocal") as? Bool ?? true
        var restored = CodexMetricReadings(fiveHourAvailable: defaults.object(forKey: keyPrefix + "fiveHourAvailable") as? Bool)
        if let data = defaults.data(forKey: keyPrefix + "quotaSnapshot"),
           let saved = try? JSONDecoder().decode(SavedQuota.self, from: data) {
            if CodexMetricReadings.confirmedFiveHourAvailability(saved.latest) != nil {
                lastConfirmedWindows = Self.cacheableQuota(saved.latest, includeCredits: false)
            } else if saved.previousWindows?.source == .appServer {
                lastConfirmedWindows = saved.previousWindows
            }
            // Older profiles can have a saved server response without a separate availability flag.
            if restored.fiveHourAvailable == nil, let lastConfirmedWindows {
                restored = CodexMetricReadings(fiveHourAvailable: CodexMetricReadings.confirmedFiveHourAvailability(lastConfirmedWindows))
            }
            if var previous = saved.previousWindows {
                previous.isStale = true
                restored.accept(previous)
            }
            var latest = saved.latest
            latest.isStale = true
            restored.accept(latest)
        }
        readings = restored
        if let data = defaults.data(forKey: keyPrefix + "accountSnapshot"),
           var saved = try? JSONDecoder().decode(AccountInfoSnapshot.self, from: data) {
            saved.isStale = true
            accountInfo = saved
        }
        reconcileQuotaWindows()
    }

    func setWorkspaceVisible(_ visible: Bool) {
        workspaceVisible = visible
        start()
    }

    func setHUDVisible(_ visible: Bool) {
        simpleHUDVisible = visible
        start()
    }

    func setProjectionVisible(_ visible: Bool) {
        guard projectionVisible != visible else { return }
        projectionVisible = visible
        start()
    }

    func setAutomaticRefresh(_ enabled: Bool) {
        automaticRefresh = enabled
        defaults.set(enabled, forKey: keyPrefix + "automatic")
        start()
    }

    func setAutomaticLocalRefresh(_ enabled: Bool) {
        guard automaticLocalRefresh != enabled else { return }
        automaticLocalRefresh = enabled
        defaults.set(enabled, forKey: keyPrefix + "automaticLocal")
        start()
    }

    func updateRefresh<Value>(_ keyPath: WritableKeyPath<RefreshOptions, Value>, to value: Value) {
        refresh[keyPath: keyPath] = value
        save(refresh, "refresh")
        stopWorkers()
        start()
    }

    func updateDisplay<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>, to value: Value) {
        display[keyPath: keyPath] = value
        if readings.fiveHourAvailable == false { display.showFiveHour = false }
        save(display, "display")
        start()
    }

    func setCustomQuotaLabel(_ value: String) {
        let label = DisplayOptions.sanitizeQuotaLabel(value)
        guard label != display.customQuotaLabel else { return }
        display.customQuotaLabel = label
        save(display, "display")
    }

    func applyPreset(_ preset: DisplayPreset) {
        display.applyPreset(preset)
        save(display, "display")
        start()
    }

    func menuInserted(_ metric: MenuBarMetric) -> Bool {
        guard let setting = visibilitySetting(metric) else { return false }
        if metric == .fiveHour, readings.fiveHourAvailable == false { return false }
        return display[keyPath: setting]
    }

    func setMenuInserted(_ metric: MenuBarMetric, _ inserted: Bool) {
        guard let setting = visibilitySetting(metric), display[keyPath: setting] != inserted else { return }
        // SwiftUI can clear the insertion binding during removal. Store the visibility already
        // confirmed by the authoritative five-hour availability transition in that case.
        if metric == .fiveHour, readings.fiveHourAvailable == false, inserted { return }
        updateDisplay(setting, to: inserted)
    }

    private func visibilitySetting(_ metric: MenuBarMetric) -> WritableKeyPath<DisplayOptions, Bool>? {
        switch metric {
        case .fiveHour: \.showFiveHour
        case .weekly: \.showWeekly
        case .tps: \.showTPS
        case .todayTokens: \.showTodayTokens
        default: nil
        }
    }

    func item(_ metric: MenuBarMetric, language: AppLanguage = L10n.language) -> MenuBarItem? {
        L10n.$languageOverride.withValue(language) {
            let item = MenuBarFormatter.items(quota: readings.displayQuota, sample: readings.lastValidResponse, options: display,
                                              todayUsage: readings.logs?.todayUsage, now: now,
                                              stale: quotaIsCached).first { $0.metric == metric }
            return item?.localizingResetTime { key in
                NavewayPreferences.text(key, in: NavewayLanguage(rawValue: language.resolvedCode()) ?? .english)
            }
        }
    }

    func quotaFocus(at date: Date? = nil) -> FocusSummary {
        FocusSummary(quota: readings.displayQuota, warning: quotaError, automaticRefresh: automaticRefresh,
                     now: date ?? now, refreshInterval: refresh.quotaInterval)
    }

    var quotaIsCached: Bool {
        switch quotaFocus().state {
        case .paused, .cached: true
        case .unavailable: readings.displayQuota != nil
        case .ready, .low, .exhausted: false
        }
    }

    func isQuotaCached(_ snapshot: QuotaSnapshot) -> Bool {
        // Credits can arrive independently of either window. Apply the core's freshness
        // bounds to their own timestamp, even when FocusSummary has no window to assess.
        let age = now.timeIntervalSince(snapshot.updatedAt)
        return !automaticRefresh || snapshot.source != .appServer || snapshot.isStale || quotaError != nil
            || !age.isFinite || age < 0 || age > max(360, refresh.quotaInterval * 2)
    }

    /// Initial reads start on the first consumer. Account reads require the scoped automatic
    /// opt-in, explicit refresh, or a permission-checked reminder calling the same feed.
    func start(resuming: Bool = false) {
        recoveryStateDidChange?()
        guard !sleeping else { return }
        let quotaVisible = menuInserted(.fiveHour) || menuInserted(.weekly)

        if permitsLocalRefresh {
            if logsWorker == nil {
                logsWorker = Task { [weak self] in
                    if resuming, let interval = self?.refresh.logInterval {
                        try? await Task.sleep(for: .seconds(interval))
                    }
                    while !Task.isCancelled, let interval = self?.refresh.logInterval {
                        await self?.refreshScheduledLogs(screenLocked: DesktopSession.current.screenLocked)
                        let delay = self?.readings.logs?.todayUsage?.isBackfilling == true ? 1 : interval
                        try? await Task.sleep(for: .seconds(delay))
                    }
                }
            }
        } else {
            logsWorker?.cancel()
            logsWorker = nil
            logsRequest.cancelAutomatic()
            if !logsRequest.isRunning { logMonitor = nil }
        }
        if hudVisible || quotaVisible || menuInserted(.todayTokens) {
            if displayWorker == nil {
                displayWorker = Task { [weak self] in
                    while !Task.isCancelled, let interval = self?.refresh.displayInterval {
                        self?.now = Date()
                        try? await Task.sleep(for: .seconds(interval))
                    }
                }
            }
        } else {
            displayWorker?.cancel()
            displayWorker = nil
        }
        if permitsAccountRecovery {
            if quotaWorker == nil {
                quotaWorker = Task { [weak self] in
                    if resuming, let interval = self?.refresh.quotaInterval {
                        try? await Task.sleep(for: .seconds(interval))
                    }
                    while !Task.isCancelled, let interval = self?.refresh.quotaInterval {
                        await self?.refreshAutomatic(.quota)
                        try? await Task.sleep(for: .seconds(interval))
                    }
                }
            }
        } else {
            quotaWorker?.cancel()
            quotaWorker = nil
        }
        if permitsAutomaticRead(hasDemand: workspaceVisible) {
            if accountWorker == nil {
                accountWorker = Task { [weak self] in
                    if resuming, let interval = self?.refresh.accountInterval {
                        try? await Task.sleep(for: .seconds(interval))
                    }
                    while !Task.isCancelled, let interval = self?.refresh.accountInterval {
                        await self?.refreshAutomatic(.history)
                        try? await Task.sleep(for: .seconds(interval))
                    }
                }
            }
        } else {
            accountWorker?.cancel()
            accountWorker = nil
        }
    }

    private func stopWorkers() {
        displayWorker?.cancel()
        displayWorker = nil
        logsWorker?.cancel()
        logsWorker = nil
        stopAccountWorkers()
    }

    private func stopAccountWorkers() {
        quotaWorker?.cancel()
        quotaWorker = nil
        accountWorker?.cancel()
        accountWorker = nil
    }

    private var quotaDemand: Bool {
        workspaceVisible || hudVisible || menuInserted(.fiveHour) || menuInserted(.weekly)
    }

    var permitsLocalRefresh: Bool {
        automaticLocalRefresh && !sleeping && (quotaDemand || menuInserted(.tps) || menuInserted(.todayTokens))
    }

    var permitsAccountRecovery: Bool { permitsAutomaticRead(hasDemand: quotaDemand) }

    private func permitsAutomaticRead(hasDemand: Bool) -> Bool {
        CodexAutomaticRefreshPolicy(optedIn: automaticRefresh, hasDemand: hasDemand,
                                    sleeping: sleeping, pathAvailable: pathAvailable).permitsAccountRead
    }

    private func gate(for feed: AccountFeed) -> RecoveryRefreshGate {
        feed == .quota ? quotaGate : accountGate
    }

    private func hasInFlightRead(_ feed: AccountFeed) -> Bool {
        feed == .quota ? quotaRequest.isRunning : accountRequest.isRunning
    }

    private func refreshAutomatic(_ feed: AccountFeed, recovering: Bool = false) async {
        let demand = feed == .quota || recovering ? quotaDemand : workspaceVisible
        guard !Task.isCancelled, permitsAutomaticRead(hasDemand: demand),
              hasInFlightRead(feed) || gate(for: feed).delay(at: Date()) == 0 else { return }
        switch feed {
        case .quota: _ = try? await refreshQuota(codexHome: home)
        case .history: await refreshAccount()
        }
    }

    func setNetworkAvailable(_ available: Bool?) {
        guard pathAvailable != available else { return }
        let recovered = pathAvailable == false && available == true
        pathAvailable = available
        if available == false {
            stopAccountWorkers()
            recoveryStateDidChange?()
        } else if recovered {
            start(resuming: true)
        }
    }

    func systemWillSleep() {
        sleeping = true
        stopWorkers()
        usageRequest.cancelAll()
        quotaRequest.cancelAll()
        accountRequest.cancelAll()
        logsRequest.cancelAll()
    }

    func systemDidWake() {
        now = Date()
        guard sleeping else { return }
        sleeping = false
        start(resuming: true)
    }

    func refreshLocalAfterRecovery(requestedAt: Date) async {
        guard permitsLocalRefresh, (lastLogPoll ?? .distantPast) < requestedAt else { return }
        await refreshLocal(automatic: true)
    }

    func refreshAccountAfterRecovery(requestedAt: Date) async {
        guard !Task.isCancelled, permitsAccountRecovery else { return }
        async let quota: Void = refreshRecovered(.quota, requestedAt: requestedAt)
        async let account: Void = refreshRecovered(.history, requestedAt: requestedAt)
        _ = await (quota, account)
    }

    private func refreshRecovered(_ feed: AccountFeed, requestedAt: Date) async {
        let currentGate = gate(for: feed)
        // A foreground or periodic read already in flight or started after the event covers this feed.
        guard !Task.isCancelled, !hasInFlightRead(feed), (currentGate.lastAttempt ?? .distantPast) < requestedAt else { return }
        let delay = currentGate.delay(at: Date())
        if delay > 0 {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        guard (gate(for: feed).lastAttempt ?? .distantPast) < requestedAt else { return }
        await refreshAutomatic(feed, recovering: true)
    }

    func refresh(_ metric: MenuBarMetric) async {
        switch metric {
        case .fiveHour, .weekly:
            _ = try? await refreshQuota(codexHome: home)
        case .tps, .todayTokens:
            await refreshLocal()
        default: break
        }
    }

    func refreshUsage() async {
        guard !Task.isCancelled, !sleeping else { return }
        _ = try? await usageRequest.read(started: {
            refreshingUsage = true
        }, operation: { [weak self] in
            guard let self else { return }
            async let quota: QuotaSnapshot? = try? refreshQuota(codexHome: home)
            async let account: Void = refreshAccount()
            await refreshLocal()
            _ = await (quota, account)
        }, finished: { [weak self] _ in
            self?.refreshingUsage = false
        })
    }

    // Keep checking at the selected cadence so unlocking does not incur a minute of lag.
    // Only the periodic log scan is throttled. Explicit reads and recovery use refreshLocal directly.
    func refreshScheduledLogs(screenLocked: Bool, at date: Date = Date()) async {
        if screenLocked, let lastLogPoll, (0..<60).contains(date.timeIntervalSince(lastLogPoll)) { return }
        await refreshLocal(automatic: true)
    }

    func refreshLocal(automatic: Bool = false) async {
        guard !Task.isCancelled, !sleeping, !automatic || automaticLocalRefresh else { return }
        _ = try? await logsRequest.read(automatic: automatic, started: {
            checkingLocal = true
        }, operation: { [weak self] in
            guard let self else { throw CancellationError() }
            lastLogPoll = Date()
            if let injectedLogPoll { return await injectedLogPoll() }
            let reader = logMonitor ?? LogMonitor(home: home, cacheURL: checkpoint, persist: checkpoint != nil)
            logMonitor = reader
            return await reader.poll()
        }, finished: { [weak self] result in
            guard let self else { return }
            checkingLocal = false
            if case .success(let latest) = result {
                readings.logs = latest
                now = Date()
            }
            if logsWorker == nil { logMonitor = nil }
        })
    }

    func refreshQuota(codexHome requestedHome: URL) async throws -> QuotaSnapshot {
        guard !Task.isCancelled, !sleeping else { throw CancellationError() }
        guard requestedHome.resolvingSymlinksInPath().standardizedFileURL.path == home.path else {
            throw CocoaError(.userCancelled)
        }
        return try await quotaRequest.read(started: {
            checkingQuota = true
        }, operation: { [weak self, home, readQuota] in
            self?.quotaGate.began(at: Date())
            return try await readQuota(home)
        }, finished: { [weak self] result in
            guard let self else { return }
            checkingQuota = false
            switch result {
            case .success(let snapshot):
                quotaGate.finished(success: true)
                quotaError = nil
                quotaDiagnosticFailure = nil
                acceptQuota(snapshot)
            case .failure(is CancellationError):
                break
            case .failure(let error):
                quotaGate.finished(success: false)
                quotaDiagnosticFailure = DiagnosticFailure(error)
                quotaError = error.localizedDescription
            }
        })
    }

    func refreshAccount() async {
        guard !Task.isCancelled, !sleeping else { return }
        var previousError: String?
        var previousDiagnostic: DiagnosticFailure?
        _ = try? await accountRequest.read(started: {
            previousError = accountError
            previousDiagnostic = accountDiagnosticFailure
            checkingAccount = true
            accountError = nil
            accountDiagnosticFailure = nil
        }, operation: { [weak self, home, readAccountInfo] in
            self?.accountGate.began(at: Date())
            return try await readAccountInfo(home)
        }, finished: { [weak self] result in
            guard let self else { return }
            checkingAccount = false
            switch result {
            case .success(let snapshot):
                accountGate.finished(success: true)
                accountInfo = snapshot
                if !snapshot.isStale { save(snapshot, "accountSnapshot") }
            case .failure(is CancellationError):
                accountError = previousError
                accountDiagnosticFailure = previousDiagnostic
            case .failure(let error):
                accountGate.finished(success: false)
                accountInfo?.isStale = true
                accountDiagnosticFailure = DiagnosticFailure(error)
                accountError = error.localizedDescription
            }
        })
    }

    private func acceptQuota(_ snapshot: QuotaSnapshot) {
        readings.accept(snapshot)
        now = Date()
        if snapshot.source == .appServer, !snapshot.isStale {
            // A credit-only response makes the displayed limits stale. Keep the original server
            // observation separate so another credit update or a log fallback cannot replace it.
            let hasWindows = snapshot.fiveHour != nil || snapshot.weekly != nil
            if hasWindows { lastConfirmedWindows = Self.cacheableQuota(snapshot, includeCredits: false) }
            save(SavedQuota(latest: Self.cacheableQuota(snapshot, includeCredits: true),
                            previousWindows: hasWindows ? nil : lastConfirmedWindows), "quotaSnapshot")
        }
        if reconcileQuotaWindows() { start() }
    }

    // A menu or HUD can be the only active consumer for the entire session.
    @discardableResult
    private func reconcileQuotaWindows() -> Bool {
        guard let available = readings.fiveHourAvailable else { return false }
        let key = keyPrefix + "fiveHourAvailable"
        if defaults.object(forKey: key) as? Bool != available { defaults.set(available, forKey: key) }
        reminders.applyWindowAvailability(available)
        guard !available, display.showFiveHour else { return false }
        display.showFiveHour = false
        save(display, "display")
        return true
    }

    private static func cacheableQuota(_ snapshot: QuotaSnapshot, includeCredits: Bool) -> QuotaSnapshot {
        let credits = includeCredits ? snapshot.resetCredits.map { summary in
            // Keep duplicate rows recognizable after reopening, without saving
            // server identifiers, descriptions or a link between snapshots.
            var aliases: [String: Int] = [:]
            let cards = summary.credits?.map { credit in
                let alias = aliases[credit.id] ?? aliases.count
                aliases[credit.id] = alias
                return ResetCredit(id: String(alias), resetType: credit.resetType, status: credit.status,
                                   grantedAt: credit.grantedAt, expiresAt: credit.expiresAt, title: credit.title)
            }
            return ResetCreditSummary(availableCount: summary.availableCount, credits: cards)
        } : nil
        return QuotaSnapshot(fiveHour: snapshot.fiveHour, weekly: snapshot.weekly,
                             updatedAt: snapshot.updatedAt, source: snapshot.source,
                             isStale: snapshot.isStale, resetCredits: credits)
    }

    private func save<Value: Encodable>(_ value: Value, _ key: String) {
        if let encoded = try? JSONEncoder().encode(value) { defaults.set(encoded, forKey: keyPrefix + key) }
    }
}
