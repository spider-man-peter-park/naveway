import CodexMeterCore
import Foundation
import ProjectionMotionKit

struct ProjectionHostInfo {
    let name: String
    let version: String
    let uptime: TimeInterval

    static func current() -> Self {
        let info = ProcessInfo.processInfo
        let os = info.operatingSystemVersion
        return Self(name: Host.current().localizedName ?? "Mac", version: "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", uptime: info.systemUptime)
    }
}

/// Always supplies the core and every module. ProjectionMotionKit uses playground defaults for omitted tiles.
@MainActor
final class ProjectionMetrics: HUDDataProviding {
    private weak var hardware: MonitorModel?
    private let codex: CodexMetricsModel
    private let sources: ProviderMetricsModel
    private let host = ProjectionHostInfo.current()

    init(hardware: MonitorModel, codex: CodexMetricsModel, sources: ProviderMetricsModel) {
        self.hardware = hardware
        self.codex = codex
        self.sources = sources
    }

    func sample(modules: Set<HUDModule>, now: Date) -> HUDDataSnapshot {
        let system = hardware?.paused == true ? nil : hardware?.snapshot
        return Self.make(now: now, host: host, source: sources.selected, readings: codex.readings,
                         quotaCached: codex.quotaIsCached, report: sources.readiness[sources.selected], system: system,
                         cpuHistory: hardware?.history.compactMap(\.cpu) ?? [])
    }

    static func make(now: Date, host: ProjectionHostInfo, source: AssistantProvider, readings: CodexMetricReadings,
                     quotaCached: Bool, report: ProviderUsageResult?, system: SystemMetricsSnapshot?,
                     cpuHistory: [Double] = []) -> HUDDataSnapshot {
        var snapshot = HUDDataSnapshot()
        snapshot.mockAI.status = ""; snapshot.mockAI.task = ""; snapshot.mockAI.model = ""; snapshot.mockAI.tokenUsage = 0
        snapshot.date = now
        snapshot.deviceName = host.name
        snapshot.osVersion = host.version
        snapshot.uptime = host.uptime
        let system = system?.fresh(at: now)
        snapshot.cpuUsage = system?.cpuUsagePercent.map { $0 / 100 }
        snapshot.gpuUsage = system?.gpuUsagePercent.map { $0 / 100 }
        snapshot.memoryUsedBytes = system?.memoryUsedBytes
        snapshot.memoryTotalBytes = system?.memoryTotalBytes
        snapshot.uploadBytesPerSecond = system?.networkUploadBytesPerSecond
        snapshot.downloadBytesPerSecond = system?.networkDownloadBytesPerSecond
        snapshot.cpuHistory = system == nil ? [] : cpuHistory.suffix(60).map { $0 / 100 }
        snapshot.moduleContent[.system] = HUDTextContent(title: "This Mac", value: host.name, subtitle: host.version,
                                                         detail: "Uptime " + Duration.seconds(host.uptime).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2)))
        snapshot.moduleContent[.performance] = HUDTextContent(title: "Hardware", value: "CPU " + SystemMetricsFormatter.percent(system?.cpuUsagePercent),
            subtitle: "GPU " + SystemMetricsFormatter.percent(system?.gpuUsagePercent), detail: "RAM " + SystemMetricsFormatter.percent(system?.memoryUsagePercent))
        snapshot.moduleContent[.network] = HUDTextContent(title: "Network", value: "↓ " + SystemMetricsFormatter.rate(system?.networkDownloadBytesPerSecond),
            subtitle: "↑ " + SystemMetricsFormatter.rate(system?.networkUploadBytesPerSecond))
        let reported = report?.provider == source && report?.snapshot?.provider == source ? report?.snapshot : nil
        let lastCheck = reported.map { "Checked " + $0.sampledAt.formatted(date: .abbreviated, time: .shortened) } ?? "No reading"
        let primary: HUDTextContent
        switch source {
        case .codex:
            let quota = readings.displayQuota
            let window = quota?.fiveHour ?? quota?.weekly
            let period = quota?.fiveHour == nil && quota?.weekly != nil ? "7-day remaining" : "5-hour remaining"
            primary = HUDTextContent(title: source.title, value: SystemMetricsFormatter.percent(window?.remainingPercent), subtitle: period,
                                     detail: quota.map { _ in quotaCached ? "Cached quota" : "Account quota" } ?? "No reading")
            snapshot.moduleContent[.ai] = HUDTextContent(title: "Account quota", value: "5h " + SystemMetricsFormatter.percent(quota?.fiveHour?.remainingPercent),
                subtitle: "7d " + SystemMetricsFormatter.percent(quota?.weekly?.remainingPercent), detail: primary.detail)
            let today = readings.logs?.todayUsage
            snapshot.moduleContent[.activity] = HUDTextContent(title: "Today · this Mac", value: TokenCountFormatter.compact(today?.displayTotal(at: now)),
                subtitle: today?.isBackfilling == true ? "Backfilling" : today?.isPartial == true ? "Partial estimate" : "Local tokens")
            snapshot.moduleContent[.controls] = HUDTextContent(title: "Latest response", value: readings.lastValidResponse.map { String(format: "%.1f TPS", $0.tokensPerSecond) } ?? "—", subtitle: "Last valid response")
        case .cursor:
            primary = HUDTextContent(title: source.title, value: SystemMetricsFormatter.percent(reported?.usedPercent), subtitle: "Allowance used", detail: lastCheck)
            snapshot.moduleContent[.ai] = HUDTextContent(title: "Account allowance", value: reported?.costUSD.map { $0.formatted(.currency(code: "USD")) } ?? "—",
                subtitle: reported?.periodLabel ?? "—", detail: lastCheck)
            snapshot.moduleContent[.activity] = HUDTextContent(title: "Reported tokens", value: TokenCountFormatter.compact(reported?.totalTokens))
            snapshot.moduleContent[.controls] = HUDTextContent(title: "Reported requests", value: reported?.requestCount?.formatted() ?? "—")
        case .deepseekHarness:
            primary = HUDTextContent(title: source.title, value: TokenCountFormatter.compact(reported?.totalTokens), subtitle: "Local session tokens", detail: lastCheck)
            snapshot.moduleContent[.ai] = HUDTextContent(title: "Local session tokens", value: primary.value,
                subtitle: reported?.isPartial == true ? "Partial coverage" : "Cumulative", detail: lastCheck)
            snapshot.moduleContent[.activity] = HUDTextContent(title: "Sessions", value: reported?.sessionCount?.formatted() ?? "—")
            snapshot.moduleContent[.controls] = HUDTextContent(title: "Decode speed", value: reported?.decodeTokensPerSecond.map { String(format: "%.1f TPS", $0) } ?? "—")
        }
        snapshot.coreContent = primary
        return snapshot
    }
}
