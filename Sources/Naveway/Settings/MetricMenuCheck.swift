import AppKit
import CodexMeterCore
import SwiftUI

/// Exercises the actual menu shortcuts without creating a status item or using any account readers.
@MainActor
enum MetricMenuCheck {
    private actor Readings {
        private(set) var count = 0
        private var pending: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func begin() async {
            count += 1
            if !released { await withCheckedContinuation { pending.append($0) } }
        }

        func holdNextRead() { released = false }

        func finish() {
            released = true
            for waiter in pending { waiter.resume() }
            pending.removeAll()
        }
    }

    static func run(in root: URL, views: inout [String: Data]) async throws -> [String: Int] {
        let suite = "Naveway.MetricCheck." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: MonitorDemand.enabledKey)
        let monitor = MonitorModel(defaults: defaults,
            deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
            thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }),
            clearPendingCPUAlert: {})
        let readings = Readings()
        defer { Task { await readings.finish() } }
        let codex = CodexMetricsModel(home: root, defaults: defaults, readQuota: { _ in
            await readings.begin()
            let weekly = QuotaWindow(usedPercent: 35, windowDurationMins: 10_080, resetsAt: nil)
            return QuotaSnapshot(fiveHour: nil, weekly: weekly, updatedAt: .now, source: .appServer)
        }, readAccountInfo: { _ in
            await readings.begin()
            return AccountInfoSnapshot(planType: "pro5x", summary: .init(lifetimeTokens: 500),
                                       dailyUsageBuckets: nil, updatedAt: .now)
        }, pollLogs: {
            await readings.begin()
            return LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false)
        })
        let providers = ProviderMetricsModel(defaults: defaults, readUsage: { source in
            await readings.begin()
            return ProviderUsageResult(provider: source, status: .notFound, message: "")
        })
        var settings = 0
        let menu = MetricDetailsMenu(initial: .metric(.weekly), codex: codex, providers: providers, monitor: monitor,
                                     refreshWhenPresented: false, openMonitor: { _ in }, openSettings: { settings += 1 },
                                     openAbout: {}, openUsage: { _ in })
        let panel = DiagnosticPanel(menu, width: 480, height: 440)
        var closed = false
        defer { if !closed { panel.close() } }
        try await Task.sleep(for: .milliseconds(120))
        guard await readings.count == 0, panel.performCommand("r", keyCode: 15) else { throw CocoaError(.fileReadUnknown) }
        for _ in 0..<80 {
            if await readings.count == 3 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        views["menuRefreshing"] = try await panel.png()
        guard codex.refreshingUsage, codex.checkingAccount, codex.checkingLocal, codex.checkingQuota,
              !panel.performCommand("r", keyCode: 15) else { throw CocoaError(.fileReadUnknown) }
        await readings.finish()
        for _ in 0..<80 where codex.refreshingUsage { try await Task.sleep(for: .milliseconds(25)) }
        views["menuReady"] = try await panel.png()
        guard !codex.refreshingUsage, codex.accountInfo?.planType == "pro5x",
              codex.readings.displayQuota?.weekly?.remainingPercent == 65,
              panel.performCommand(",", keyCode: 43) else { throw CocoaError(.fileReadUnknown) }
        let count = await readings.count
        guard settings == 1, count == 3 else { throw CocoaError(.fileReadUnknown) }
        // Close during the second refresh while all three synthetic transports still hold their replies.
        await readings.holdNextRead()
        guard panel.performCommand("r", keyCode: 15) else { throw CocoaError(.fileReadUnknown) }
        for _ in 0..<80 {
            if await readings.count == count * 2 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let pending = await readings.count - count
        guard pending == count, codex.checkingQuota, codex.checkingAccount, codex.checkingLocal else {
            throw CocoaError(.fileReadUnknown)
        }
        panel.close()
        closed = true
        func stillWaiting() -> Bool {
            codex.refreshingUsage || codex.checkingQuota || codex.checkingAccount || codex.checkingLocal
        }
        for _ in 0..<80 where stillWaiting() { try await Task.sleep(for: .milliseconds(25)) }
        guard !stillWaiting(), codex.readings.displayQuota?.weekly?.remainingPercent == 65 else {
            throw CocoaError(.fileReadUnknown)
        }
        return ["readers": count, "settings": settings, "releasedOnClose": pending]
    }
}
