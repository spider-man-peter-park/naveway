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
                         focus: codex.quotaFocus(at: now), report: sources.readiness[sources.selected], system: system,
                         cpuHistory: hardware?.history.compactMap(\.cpu) ?? [],
                         automaticLocalRefresh: codex.automaticLocalRefresh,
                         automaticProviderRefresh: sources.autoRefresh(sources.selected),
                         language: NavewayPreferences.shared.language.codexMeterLanguage,
                         localize: NavewayPreferences.shared.text)
    }

    static func make(now: Date, host: ProjectionHostInfo, source: AssistantProvider, readings: CodexMetricReadings,
                     focus: FocusSummary, report: ProviderUsageResult?, system: SystemMetricsSnapshot?,
                     cpuHistory: [Double] = [], automaticLocalRefresh: Bool = true, automaticProviderRefresh: Bool = true,
                     language: AppLanguage = .english,
                     localize: (String) -> String = { $0 }) -> HUDDataSnapshot {
        var snapshot = HUDDataSnapshot()
        snapshot.mockAI.status = ""; snapshot.mockAI.task = ""; snapshot.mockAI.model = ""; snapshot.mockAI.tokenUsage = 0
        snapshot.date = now
        snapshot.deviceName = host.name
        snapshot.osVersion = host.version
        snapshot.uptime = host.uptime
        let locale = Locale(identifier: language.resolvedCode())
        let system = system?.fresh(at: now)
        snapshot.cpuUsage = system?.cpuUsagePercent.map { $0 / 100 }
        snapshot.gpuUsage = system?.gpuUsagePercent.map { $0 / 100 }
        snapshot.memoryUsedBytes = system?.memoryUsedBytes
        snapshot.memoryTotalBytes = system?.memoryTotalBytes
        snapshot.uploadBytesPerSecond = system?.networkUploadBytesPerSecond
        snapshot.downloadBytesPerSecond = system?.networkDownloadBytesPerSecond
        snapshot.cpuHistory = system == nil ? [] : cpuHistory.suffix(60).map { $0 / 100 }
        snapshot.moduleContent[.system] = HUDTextContent(title: localize("This Mac"), value: host.name, subtitle: host.version,
                                                         detail: localize("Uptime") + " " + Duration.seconds(host.uptime).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2).locale(locale)))
        snapshot.moduleContent[.performance] = HUDTextContent(title: localize("Hardware"), value: "CPU " + SystemMetricsFormatter.percent(system?.cpuUsagePercent),
            subtitle: "GPU " + SystemMetricsFormatter.percent(system?.gpuUsagePercent), detail: "RAM " + SystemMetricsFormatter.percent(system?.memoryUsagePercent))
        snapshot.moduleContent[.network] = HUDTextContent(title: localize("Network"), value: "↓ " + SystemMetricsFormatter.rate(system?.networkDownloadBytesPerSecond),
            subtitle: "↑ " + SystemMetricsFormatter.rate(system?.networkUploadBytesPerSecond))
        let reported = report?.displaySnapshot(for: source, at: now)
        let lastCheck = reported.map {
            let date = $0.sampledAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
            return String(format: localize("Checked %@"), date)
        } ?? localize("No reading")
        let providerStatus: String
        if report?.provider == source && report?.status == .loading {
            providerStatus = localize("Checking…")
        } else if !automaticProviderRefresh {
            providerStatus = localize("Automatic refresh paused")
        } else if reported?.isPartial == true {
            providerStatus = localize("Partial coverage")
        } else {
            providerStatus = lastCheck
        }
        let providerWarning = !automaticProviderRefresh || reported == nil || reported?.isPartial == true || report?.status == .loading
        let primary: HUDTextContent
        switch source {
        case .codex:
            let quota = readings.displayQuota
            let period = focus.limitingMetric.map { $0 == .weekly ? "7-day remaining" : "5-hour remaining" }
            let status = L10n.$languageOverride.withValue(language) { focus.title }
            primary = HUDTextContent(title: source.title, value: focus.window?.remainingPercentLabel ?? "—",
                                     subtitle: localize(period ?? "Remaining quota"), detail: status,
                                     warning: focus.state != .ready)
            snapshot.moduleContent[.ai] = HUDTextContent(title: localize("Account quota"),
                value: "5h " + (quota?.fiveHour?.remainingPercentLabel ?? "—"),
                subtitle: "7d " + (quota?.weekly?.remainingPercentLabel ?? "—"), detail: status, warning: primary.warning)
            let today = readings.logs?.todayUsage
            let activity = today?.isBackfilling == true && automaticLocalRefresh ? "Backfilling" :
                today?.isPartial == true || today?.isBackfilling == true ? "Partial estimate" : "Local tokens"
            let paused = automaticLocalRefresh ? "" : localize("Local refresh paused")
            snapshot.moduleContent[.activity] = HUDTextContent(title: localize("Today · this Mac"), value: TokenCountFormatter.compact(today?.displayTotal(at: now)),
                subtitle: localize(activity), detail: paused)
            snapshot.moduleContent[.controls] = HUDTextContent(title: localize("Latest response"),
                value: readings.lastValidResponse.map { String(format: "%.1f TPS", $0.tokensPerSecond) } ?? "—",
                subtitle: localize("Last valid response"), detail: paused)
        case .cursor:
            let allowance = CursorAllowance(reported, locale: locale)
            primary = HUDTextContent(title: source.title, value: allowance.used ?? "—",
                subtitle: localize("Allowance used"), detail: providerStatus, warning: providerWarning)
            let period = reported?.periodLabel.map(localize) ?? ""
            let coverage = reported?.isPartial == true ? localize("Partial coverage") : ""
            let hasBoth = allowance.cost != nil && allowance.limit != nil
            let title = allowance.cost != nil ? "Included usage" : (allowance.limit != nil ? "Included allowance" : "Allowance remaining")
            let subtitle = hasBoth ? localize("Included allowance") + " " + (allowance.limit ?? "") : period
            let detail = [hasBoth ? period : "", coverage].filter { !$0.isEmpty }.joined(separator: " · ")
            snapshot.moduleContent[.ai] = HUDTextContent(title: localize(title),
                value: allowance.cost ?? allowance.limit ?? allowance.remaining ?? "—", subtitle: subtitle,
                detail: detail, footnote: lastCheck, warning: reported?.isPartial == true)
            snapshot.moduleContent[.activity] = HUDTextContent(title: localize("Reported tokens"), value: TokenCountFormatter.compact(reported?.totalTokens))
            snapshot.moduleContent[.controls] = HUDTextContent(title: localize("Reported requests"), value: reported?.requestCount?.formatted(.number.locale(locale)) ?? "—")
        case .deepseekHarness:
            primary = HUDTextContent(title: source.title, value: TokenCountFormatter.compact(reported?.totalTokens),
                subtitle: localize("Local session tokens"), detail: providerStatus, warning: providerWarning)
            snapshot.moduleContent[.ai] = HUDTextContent(title: localize("Local session tokens"), value: primary.value,
                subtitle: localize(reported?.isPartial == true ? "Partial coverage" : "Cumulative"), detail: lastCheck)
            snapshot.moduleContent[.activity] = HUDTextContent(title: localize("Sessions"), value: reported?.sessionCount?.formatted(.number.locale(locale)) ?? "—")
            snapshot.moduleContent[.controls] = HUDTextContent(title: localize("Decode speed"), value: reported?.decodeTokensPerSecond.map { String(format: "%.1f TPS", $0) } ?? "—")
        }
        snapshot.coreContent = primary
        return snapshot
    }
}
