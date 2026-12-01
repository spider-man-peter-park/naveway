import CodexMeterCore
import SwiftUI

struct CodexMetricDetails: View {
    let model: CodexMetricsModel
    let metric: MenuBarMetric
    let openUsage: () -> Void
    @ViewState private var refreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(CodexMetricLabel.title(metric)).font(.headline)
            switch metric {
            case .fiveHour, .weekly: quota
            case .tps: response
            case .todayTokens: tokens
            default: Text("This metric is unavailable.").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(refreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise", action: refresh)
                    .disabled(refreshing || ((metric == .fiveHour || metric == .weekly) && model.checkingQuota))
                Spacer()
                Button("Open Usage", action: openUsage)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    @ViewBuilder private var quota: some View {
        if let snapshot = model.readings.displayQuota,
           let window = (metric == .fiveHour ? snapshot.fiveHour : snapshot.weekly) {
            LabeledContent("Remaining", value: SystemMetricsFormatter.percent(window.remainingPercent))
            if let reset = window.resetsAt {
                LabeledContent("Resets", value: reset.formatted(date: .abbreviated, time: .shortened))
            }
            Text(model.quotaIsCached ? "Cached account reading" : "Live account reading")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Quota is unavailable. Refresh to check the account.")
                .foregroundStyle(.secondary)
        }
        if let reason = model.quotaError { Text(reason).font(.caption).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var response: some View {
        if let sample = model.readings.lastValidResponse {
            LabeledContent("Output speed", value: sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1))) + " TPS")
            LabeledContent("Completed", value: sample.completedAt.formatted(date: .abbreviated, time: .shortened))
            if model.readings.logs?.hasUnmeasurableResponse == true {
                Text("A newer response has no measurable timing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text("No measurable local response is available.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var tokens: some View {
        if let usage = model.readings.logs?.todayUsage, let total = usage.displayTotal(at: model.now) {
            LabeledContent("Total", value: total.formatted())
            LabeledContent("Input", value: usage.input.formatted())
            LabeledContent("Output", value: usage.output.formatted())
            Text(usage.isPartial || usage.isBackfilling ? "Partial local estimate" : "Local estimate")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Today's local token estimate is unavailable.").foregroundStyle(.secondary)
        }
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await model.refresh(metric)
            refreshing = false
        }
    }
}

struct HardwareMetricDetails: View {
    let model: MonitorModel
    let readout: MonitorReadout
    let openMonitor: () -> Void

    var body: some View {
        let snapshot = model.paused ? nil : model.snapshot?.fresh()
        VStack(alignment: .leading, spacing: 10) {
            Text(readout.rawValue).font(.headline)
            switch readout {
            case .cpu:
                LabeledContent("Usage", value: SystemMetricsFormatter.percent(snapshot?.cpuUsagePercent))
                if let count = snapshot?.logicalCoreCount {
                    LabeledContent("Logical cores", value: count.formatted())
                }
            case .gpu:
                LabeledContent("Usage", value: SystemMetricsFormatter.percent(snapshot?.gpuUsagePercent))
            case .memory:
                LabeledContent("In use", value: SystemMetricsFormatter.bytes(snapshot?.memoryUsedBytes))
                LabeledContent("Physical memory", value: SystemMetricsFormatter.bytes(snapshot?.memoryTotalBytes))
            case .network:
                LabeledContent("Upload", value: SystemMetricsFormatter.rate(snapshot?.networkUploadBytesPerSecond))
                LabeledContent("Download", value: SystemMetricsFormatter.rate(snapshot?.networkDownloadBytesPerSecond))
            }
            if model.paused { Text("Hardware sampling paused").font(.caption).foregroundStyle(.secondary) }
            Divider()
            HStack {
                Button("Open Monitor", action: openMonitor)
                Spacer()
                Button("Floating Monitor") { model.showHUD() }
            }
            Button(model.projection.enabled ? "Hide Projection HUD" : "Show Projection HUD") {
                model.projection.enabled.toggle()
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

struct UsageSourceMenu: View {
    let initialProvider: AssistantProvider
    let codexMetric: MenuBarMetric
    let codex: CodexMetricsModel
    let providers: ProviderMetricsModel
    let openUsage: (AssistantProvider) -> Void
    @ViewState private var selected: AssistantProvider?

    var body: some View {
        let active = selected ?? initialProvider
        VStack(alignment: .leading, spacing: 0) {
            Picker("Usage source", selection: Binding(get: { active }, set: { selected = $0 })) {
                ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
            }
            .padding([.top, .horizontal], 14)
            if active == .codex {
                let metric = initialProvider != .codex && codex.readings.fiveHourAvailable == false ? .weekly : codexMetric
                CodexMetricDetails(model: codex, metric: metric) { openUsage(.codex) }
            } else {
                ProviderMetricDetails(model: providers, provider: active) { openUsage(active) }
            }
        }
        .frame(width: 300)
        .onDisappear { selected = nil }
    }
}

struct ProviderMetricDetails: View {
    let model: ProviderMetricsModel
    let provider: AssistantProvider
    let openUsage: () -> Void

    var body: some View {
        let result = model.readiness[provider]
        VStack(alignment: .leading, spacing: 10) {
            Text(provider.title).font(.headline)
            if let snapshot = result?.snapshot, result?.status == .ready || result?.status == .loading {
                if provider == .cursor {
                    if let used = snapshot.usedPercent {
                        LabeledContent("Allowance used", value: SystemMetricsFormatter.percent(used))
                    }
                    if let period = snapshot.periodLabel { LabeledContent("Period", value: period) }
                    if let limit = snapshot.limitUSD { LabeledContent("Included allowance", value: limit.formatted(.currency(code: "USD"))) }
                    if let cost = snapshot.costUSD {
                        LabeledContent("Included usage", value: cost.formatted(.currency(code: "USD")))
                    }
                    if let end = snapshot.resetAt {
                        LabeledContent("Resets", value: end.formatted(date: .abbreviated, time: .shortened))
                    }
                } else {
                    LabeledContent("Cumulative local tokens", value: snapshot.totalTokens?.formatted() ?? "—")
                    LabeledContent("Sessions", value: snapshot.sessionCount?.formatted() ?? "—")
                }
                LabeledContent("Last checked", value: snapshot.sampledAt.formatted(date: .abbreviated, time: .shortened))
                if snapshot.isPartial { Text("Partial coverage").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("No usage measurement is available.").foregroundStyle(.secondary)
            }
            if !model.autoRefresh(provider) {
                Label("Automatic refresh paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let reason = result?.message, !reason.isEmpty {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh(provider) } }
                    .disabled(result?.status == .loading)
                Spacer()
                Button("Open Usage", action: openUsage)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
