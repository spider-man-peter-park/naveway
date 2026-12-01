import CodexMeterCore
import CryptoKit
import Foundation

struct CodexMetricReadings {
    var logs: LogSnapshot?
    var accountQuota: QuotaSnapshot?
    var quotaWindows: QuotaSnapshot?
    private(set) var fiveHourAvailable: Bool?

    init(fiveHourAvailable: Bool? = nil) {
        self.fiveHourAvailable = fiveHourAvailable
    }

    var lastValidResponse: TPSSample? { validResponses.last }

    var validResponses: [TPSSample] {
        guard let logs else { return [] }
        let candidates = logs.recentSamples + (logs.latestSample.map { [$0] } ?? [])
        var byID: [String: TPSSample] = [:]
        for sample in candidates where sample.elapsedSeconds.isFinite && sample.elapsedSeconds > 0
            && sample.outputTokens >= 0 && sample.tokensPerSecond.isFinite {
            byID[sample.id] = sample
        }
        return byID.values.sorted {
            if $0.completedAt == $1.completedAt { return $0.id < $1.id }
            return $0.completedAt < $1.completedAt
        }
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

    mutating func accept(_ snapshot: QuotaSnapshot) {
        accountQuota = snapshot
        let hasWindows = snapshot.fiveHour != nil || snapshot.weekly != nil
        guard hasWindows else { return }
        quotaWindows = snapshot
        if snapshot.source == .appServer, !snapshot.isStale {
            fiveHourAvailable = snapshot.fiveHour != nil
        }
    }
}

@MainActor
@Observable
final class CodexMetricsModel {
    static let shared = CodexMetricsModel()
    static let menuMetrics: [MenuBarMetric] = [.fiveHour, .weekly, .tps, .todayTokens]

    private(set) var readings: CodexMetricReadings
    private(set) var accountInfo: AccountInfoSnapshot?
    private(set) var quotaError: String?
    private(set) var accountError: String?
    private(set) var quotaDiagnosticFailure: DiagnosticFailure?
    private(set) var accountDiagnosticFailure: DiagnosticFailure?
    private(set) var checkingQuota = false
    private(set) var checkingAccount = false
    private(set) var now = Date()
    private(set) var display: DisplayOptions
    private(set) var refresh: RefreshOptions
    private(set) var automaticRefresh: Bool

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
    private var quotaGate = RecoveryRefreshGate(minimumInterval: 60, maximumBackoff: 900)
    private var accountGate = RecoveryRefreshGate(minimumInterval: 300, maximumBackoff: 1_800)

    @ObservationIgnored private var quotaRequest: Task<QuotaSnapshot, Error>?
    @ObservationIgnored private var accountRequest: Task<AccountInfoSnapshot, Error>?
    @ObservationIgnored private var logsRequest: Task<Void, Never>?
    @ObservationIgnored private var displayWorker: Task<Void, Never>?
    @ObservationIgnored private var logsWorker: Task<Void, Never>?
    @ObservationIgnored private var quotaWorker: Task<Void, Never>?
    @ObservationIgnored private var accountWorker: Task<Void, Never>?
    @ObservationIgnored private var calibration: Task<Void, Never>?
    @ObservationIgnored private lazy var recovery = CodexRefreshRecovery(
        willSleep: { [weak self] in self?.systemWillSleep() },
        didWake: { [weak self] canRefresh in self?.systemDidWake(canRefresh: canRefresh) },
        reconnected: { [weak self] in self?.requestCalibration() }
    )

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
        readings = CodexMetricReadings(fiveHourAvailable: defaults.object(forKey: keyPrefix + "fiveHourAvailable") as? Bool)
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

    func updateRefresh<Value>(_ keyPath: WritableKeyPath<RefreshOptions, Value>, to value: Value) {
        refresh[keyPath: keyPath] = value
        save(refresh, "refresh")
        stopWorkers()
        start()
    }

    func updateDisplay<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>, to value: Value) {
        display[keyPath: keyPath] = value
        save(display, "display")
        start()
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
        guard let setting = visibilitySetting(metric) else { return }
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

    func item(_ metric: MenuBarMetric) -> MenuBarItem? {
        MenuBarFormatter.items(quota: readings.displayQuota, sample: readings.lastValidResponse, options: display,
                                      todayUsage: readings.logs?.todayUsage, now: now,
                                      stale: quotaIsCached).first { $0.metric == metric }
    }

    var quotaIsCached: Bool {
        guard let quota = readings.displayQuota else { return false }
        return quota.source != .appServer || quota.isStale || quotaError != nil
            || now.timeIntervalSince(quota.updatedAt) > 300
    }

    /// Initial reads start on the first consumer. Account reads require the scoped automatic
    /// opt-in, explicit refresh, or a permission-checked reminder calling the same feed.
    func start() {
        let quotaVisible = menuInserted(.fiveHour) || menuInserted(.weekly)
        let localVisible = menuInserted(.tps) || menuInserted(.todayTokens)
        let localDemand = workspaceVisible || hudVisible || localVisible || quotaVisible
        recovery.observe(wake: localDemand || sleeping, path: automaticRefresh && quotaDemand)
        if !automaticRefresh || !quotaDemand {
            calibration?.cancel()
            calibration = nil
        }
        guard !sleeping else { return }

        if localDemand {
            if logsWorker == nil {
                logsWorker = Task { [weak self] in
                    while !Task.isCancelled, let interval = self?.refresh.logInterval {
                        await self?.refreshLocal()
                        let delay = self?.readings.logs?.todayUsage?.isBackfilling == true ? 1 : interval
                        try? await Task.sleep(for: .seconds(delay))
                    }
                }
            }
        } else {
            logsWorker?.cancel()
            logsWorker = nil
            logMonitor = nil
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
        if automaticRefresh && quotaDemand {
            if quotaWorker == nil {
                quotaWorker = Task { [weak self] in
                    while !Task.isCancelled, let interval = self?.refresh.quotaInterval {
                        await self?.refreshAutomaticQuota()
                        try? await Task.sleep(for: .seconds(interval))
                    }
                }
            }
        } else {
            quotaWorker?.cancel()
            quotaWorker = nil
        }
        if automaticRefresh && workspaceVisible {
            if accountWorker == nil {
                accountWorker = Task { [weak self] in
                    while !Task.isCancelled, let interval = self?.refresh.accountInterval {
                        await self?.refreshAutomaticAccount()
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
        quotaWorker?.cancel()
        quotaWorker = nil
        accountWorker?.cancel()
        accountWorker = nil
    }

    private var quotaDemand: Bool {
        workspaceVisible || hudVisible || menuInserted(.fiveHour) || menuInserted(.weekly)
    }

    private func refreshAutomaticQuota() async {
        let policy = CodexAutomaticRefreshPolicy(optedIn: automaticRefresh, hasDemand: quotaDemand,
                                                  sleeping: sleeping, pathAvailable: recovery.pathAvailable)
        guard policy.permitsAccountRead,
              quotaRequest != nil || quotaGate.delay(at: Date()) == 0 else { return }
        _ = try? await refreshQuota(codexHome: home)
    }

    private func refreshAutomaticAccount() async {
        let policy = CodexAutomaticRefreshPolicy(optedIn: automaticRefresh, hasDemand: workspaceVisible,
                                                  sleeping: sleeping, pathAvailable: recovery.pathAvailable)
        guard policy.permitsAccountRead,
              accountRequest != nil || accountGate.delay(at: Date()) == 0 else { return }
        await refreshAccount()
    }

    private func systemWillSleep() {
        sleeping = true
        stopWorkers()
        calibration?.cancel()
        calibration = nil
    }

    private func systemDidWake(canRefresh: Bool) {
        sleeping = false
        now = Date()
        if canRefresh { requestCalibration() }
        start()
    }

    private func requestCalibration() {
        guard automaticRefresh, quotaDemand, !sleeping, calibration == nil else { return }
        calibration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) }
            catch { return }
            guard let self else { return }
            // Other consumers reuse any in-flight read and the recent-attempt gates
            // suppress a duplicate when the periodic or manual check already ran.
            async let quota: Void = self.refreshAutomaticQuota()
            async let account: Void = self.refreshAutomaticAccount()
            await self.refreshLocal()
            _ = await (quota, account)
            if !Task.isCancelled { self.calibration = nil }
        }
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

    func refreshLocal() async {
        guard !Task.isCancelled else { return }
        if let logsRequest { await logsRequest.value; return }
        let pollLogs: @Sendable () async -> LogSnapshot
        if let injectedLogPoll {
            pollLogs = injectedLogPoll
        } else {
            let reader = logMonitor ?? LogMonitor(home: home, cacheURL: checkpoint, persist: checkpoint != nil)
            logMonitor = reader
            pollLogs = { await reader.poll() }
        }
        let pending = Task { [weak self] in
            let latest = await pollLogs()
            self?.readings.logs = latest
            self?.now = Date()
            self?.logsRequest = nil
            if self?.logsWorker == nil { self?.logMonitor = nil }
        }
        logsRequest = pending
        await pending.value
    }

    func refreshQuota(codexHome requestedHome: URL) async throws -> QuotaSnapshot {
        guard !Task.isCancelled else { throw CancellationError() }
        guard requestedHome.resolvingSymlinksInPath().standardizedFileURL.path == home.path else {
            throw CocoaError(.userCancelled)
        }
        if let quotaRequest { return try await quotaRequest.value }
        checkingQuota = true
        quotaError = nil
        quotaDiagnosticFailure = nil
        quotaGate.began(at: Date())
        let pending = Task { [weak self, home, readQuota] in
            defer {
                self?.quotaRequest = nil
                self?.checkingQuota = false
            }
            do {
                let snapshot = try await readQuota(home)
                self?.quotaGate.finished(success: true)
                self?.acceptQuota(snapshot)
                return snapshot
            } catch {
                self?.quotaGate.finished(success: false)
                self?.quotaDiagnosticFailure = DiagnosticFailure(error)
                self?.quotaError = error.localizedDescription
                throw error
            }
        }
        quotaRequest = pending
        return try await pending.value
    }

    func refreshAccount() async {
        guard !Task.isCancelled else { return }
        if let accountRequest { _ = try? await accountRequest.value; return }
        checkingAccount = true
        accountError = nil
        accountDiagnosticFailure = nil
        accountGate.began(at: Date())
        let pending = Task { [weak self, home, readAccountInfo] in
            defer {
                self?.accountRequest = nil
                self?.checkingAccount = false
            }
            do {
                let snapshot = try await readAccountInfo(home)
                self?.accountGate.finished(success: true)
                self?.accountInfo = snapshot
                return snapshot
            } catch {
                self?.accountGate.finished(success: false)
                self?.accountInfo?.isStale = true
                self?.accountDiagnosticFailure = DiagnosticFailure(error)
                self?.accountError = error.localizedDescription
                throw error
            }
        }
        accountRequest = pending
        _ = try? await pending.value
    }

    private func acceptQuota(_ snapshot: QuotaSnapshot) {
        readings.accept(snapshot)
        now = Date()
        if let available = readings.fiveHourAvailable {
            defaults.set(available, forKey: keyPrefix + "fiveHourAvailable")
            if !available && display.showFiveHour {
                display.showFiveHour = false
                save(display, "display")
                start()
            }
        }
    }

    private func save<Value: Encodable>(_ value: Value, _ key: String) {
        if let encoded = try? JSONEncoder().encode(value) { defaults.set(encoded, forKey: keyPrefix + key) }
    }
}
