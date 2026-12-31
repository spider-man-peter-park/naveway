import AppKit
import CodexMeterCore
import SwiftUI

struct CodexMetricDetails: View {
    let model: CodexMetricsModel
    let metric: MenuBarMetric
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if metric != .todayTokens { Text(CodexMetricLabel.title(metric)).font(.headline) }
            switch metric {
            case .fiveHour, .weekly:
                CodexSubscriptionSummary(account: model.accountInfo, checking: model.checkingAccount)
                Divider()
                quota
                Divider()
                Text("Reset credits").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                CodexResetCreditsDetails(model: model)
            case .tps: CodexResponseDetails(model: model)
            case .todayTokens:
                CodexLocalUsageSection(model: model, inPopover: true)
                Divider()
                CodexAccountUsageSection(model: model, inPopover: true)
            default: Text("This metric is unavailable.").foregroundStyle(.secondary)
            }
            if !model.automaticRefresh && metric != .tps && !showsQuotaStatus {
                Label("Automatic account refresh paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var showsQuotaStatus: Bool {
        (metric == .fiveHour || metric == .weekly) && model.readings.displayQuota != nil
    }

    @ViewBuilder private var quota: some View {
        if let snapshot = model.readings.displayQuota {
            let summary = model.quotaFocus()
            if summary.state != .ready {
                CodexQuotaStatus(summary: summary, selectedMetric: metric)
                Divider()
            }
            if let window = (metric == .fiveHour ? snapshot.fiveHour : snapshot.weekly) {
                LabeledContent("Remaining", value: window.remainingPercentLabel)
                ProgressView(value: window.remainingPercent, total: 100)
                    .accessibilityLabel("Remaining quota")
                    .accessibilityValue(Text(verbatim: window.remainingPercentLabel))
                if let reset = window.resetsAt {
                    LabeledContent("Resets", value: reset.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                }
            } else {
                Text("Quota window unavailable").foregroundStyle(.secondary)
            }
        } else if model.checkingQuota {
            Text("Checking plan limits…").foregroundStyle(.secondary)
        } else {
            Text("Quota is unavailable. Refresh to check the account.")
                .foregroundStyle(.secondary)
        }
        if !model.checkingQuota, let reason = model.quotaError {
            Text(LocalizedStringKey(reason)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct CodexResponseDetails: View {
    let model: CodexMetricsModel
    @Environment(\.locale) private var locale

    var body: some View {
        if let sample = model.readings.lastValidResponse {
            LabeledContent("Output speed", value: sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " TPS")
            LabeledContent("Model") {
                if let name = sample.model { Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name) }
                else { Text("Unknown model") }
            }
            LabeledContent("Completed", value: sample.completedAt.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale)))
            if sample.isEstimated { Text("Timing is estimated from local logs.").font(.caption).foregroundStyle(.secondary) }
            LabeledContent("Output tokens") { CodexTokenValue(count: sample.outputTokens) }
            if model.readings.logs?.hasUnmeasurableResponse == true {
                Text("A newer response has no measurable timing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.readings.logs?.historyIsUnattributed == true {
                Text("The session source is unknown and may be the Codex CLI.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        CodexLocalRefreshControl(model: model)
        CodexResponseHistoryGroup(readings: model.readings, automaticRefresh: model.automaticLocalRefresh, expanded: true)
    }
}

struct HardwareMetricDetails: View {
    let model: MonitorModel
    let readout: MonitorReadout

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HardwareReadoutContent(model: model, readout: readout)
            Divider()
            Button("Floating Monitor") { model.showHUD() }
            Button(LocalizedStringKey(model.projection.enabled ? "Hide Projection HUD" : "Show Projection HUD")) {
                model.projection.enabled.toggle()
            }
            Button(LocalizedStringKey(model.monitoringEnabled ? "Stop Hardware Monitoring" : "Start Hardware Monitoring")) {
                model.monitoringEnabled.toggle()
            }
        }
    }
}

struct HardwareReadoutContent: View {
    let model: MonitorModel
    let readout: MonitorReadout
    var chartHeight: CGFloat = 92

    var body: some View {
        if !model.monitoringEnabled {
            Text("Hardware monitoring stopped").foregroundStyle(.secondary)
        } else if model.paused {
            Text("Hardware sampling paused").foregroundStyle(.secondary)
        } else if readout == .disk {
            StartupDiskDetails(reading: model.currentDiskSpace)
        } else if let snapshot = model.snapshot?.fresh() {
            detailRows(snapshot)
        } else {
            Text("Waiting for a sample…").foregroundStyle(.secondary)
        }
    }

    private func detailRows(_ snapshot: SystemMetricsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if readout.historyValue != nil {
                Text("Usage · Last Two Minutes").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                HardwareHistoryChart(history: model.history, readouts: [readout], height: chartHeight,
                                     title: "Usage · Last Two Minutes")
                Divider()
            }
            HardwareDetailRows(readout: readout, snapshot: snapshot,
                               detailsAvailable: model.detailsAvailable(for: readout),
                               applicationMemory: readout == .memory ? model.applicationMemory : nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .monospacedDigit()
    }
}

// Recreating a ProgressView on every poll can leave KVO registrations behind.
// Keep a single indicator and stop its animation between refreshes.
private struct RefreshSpinner: NSViewRepresentable {
    let refreshing: Bool

    func makeNSView(context: Context) -> NSProgressIndicator {
        let view = NSProgressIndicator()
        view.style = .spinning
        view.controlSize = .small
        view.isIndeterminate = true
        view.isDisplayedWhenStopped = false
        return view
    }

    func updateNSView(_ view: NSProgressIndicator, context: Context) {
        if refreshing {
            view.startAnimation(nil)
        } else {
            view.stopAnimation(nil)
        }
    }
}

struct UsageRefreshButton: View {
    let title: LocalizedStringKey
    let refreshing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                // Reserve the same width for both states so a refresh cannot resize the popover.
                ZStack {
                    Text(title).opacity(refreshing ? 0 : 1)
                    Text("Refreshing…").opacity(refreshing ? 1 : 0)
                }
            } icon: {
                Image(systemName: "arrow.clockwise").opacity(refreshing ? 0 : 1)
                    .overlay {
                        RefreshSpinner(refreshing: refreshing).fixedSize().accessibilityHidden(true)
                    }
            }
        }
        .disabled(refreshing)
        .accessibilityLabel(refreshing ? Text("Refreshing…") : Text(title))
    }
}

struct MetricDetailViewport: ViewModifier {
    let height: CGFloat
    @ViewState private var tracking = Set<ObjectIdentifier>()
    @ViewState private var heldHeight: CGFloat?

    func body(content: Content) -> some View {
        content
            .frame(height: heldHeight ?? height)
            // AppKit moves an open menu with its anchor when fresh samples resize the popover.
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
                guard let menu = note.object as? NSMenu else { return }
                if tracking.isEmpty { heldHeight = height }
                tracking.insert(ObjectIdentifier(menu))
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { note in
                guard let menu = note.object as? NSMenu, tracking.remove(ObjectIdentifier(menu)) != nil else { return }
                if tracking.isEmpty { heldHeight = nil }
            }
            .onDisappear {
                tracking.removeAll()
                heldHeight = nil
            }
    }
}

struct MetricDetailsMenu: View {
    let initial: MetricDestination
    let codex: CodexMetricsModel
    let providers: ProviderMetricsModel
    let monitor: MonitorModel
    var refreshWhenPresented = true
    let openMonitor: (MonitorReadout) -> Void
    let openSettings: () -> Void
    let openAbout: () -> Void
    let openUsage: (UsageTarget) -> Void
    @Environment(\.locale) private var locale
    @ViewState private var session = MetricMenuSession()
    @ViewState private var pendingRefresh: Refresh?
    @ViewState private var demandID = UUID()
    @Environment(\.metricPanelLimits) private var limits
    @ViewState private var contentHeight: CGFloat = 180
    @ViewState private var headerHeight: CGFloat = 44
    @ViewState private var footerHeight: CGFloat = 44

    private struct Refresh: Equatable {
        let provider: AssistantProvider
        let id = UUID()
    }

    private var active: MetricDestination {
        (session.selected ?? initial).resolved(fiveHourAvailable: codex.readings.fiveHourAvailable)
    }

    private var readingTime: MetricReadingTime? {
        switch active {
        case .hardware(let readout):
            guard monitor.monitoringEnabled, !monitor.paused else { return nil }
            return .hardware(readout, sample: monitor.snapshot?.fresh()?.sampledAt, disk: monitor.currentDiskSpace?.sampledAt)
        case .metric(let metric):
            return .codex(metric, readings: codex.readings, cached: codex.quotaIsCached, now: codex.now)
        case .provider(let provider):
            return .provider(provider, result: providers.readiness[provider])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if case .hardware(let readout) = active {
                    Text(LocalizedStringKey(readout.rawValue)).font(.headline).accessibilityAddTraits(.isHeader)
                } else if let provider = active.source {
                    Picker("Usage source", selection: Binding(get: { provider }, set: { source in
                        choose(session.destination(for: source, initial: initial))
                    })) {
                        ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
                    }
                }
                Spacer(minLength: 4)
                otherDetails
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Divider() }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    NavewayReleaseLink()
                    details.padding(14)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(MetricDetailViewport(height: limits.bodyHeight(content: contentHeight, header: headerHeight, footer: footerHeight)))
            .id(active)

            ViewThatFits(in: .horizontal) {
                footer
                footer.labelStyle(.iconOnly)
            }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .overlay(alignment: .top) { Divider() }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
        }
        .frame(width: limits.width(for: active))
        .fixedSize(horizontal: false, vertical: true)
        .background {
            MetricMenuPresentation { [demandID] visibility in
                let provider = session.visibilityChanged(visibility, initial: initial,
                                                         refreshWhenPresented: refreshWhenPresented)
                monitor.setDetailPopover(session.hardwareDemand(initial: initial), id: demandID)
                if !visibility.orderedIn { pendingRefresh = nil }
                if let provider { refresh(provider) }
            }
        }
        // A dismissed popover can stay mounted. Release its waiter without cancelling shared consumers.
        .task(id: pendingRefresh) { [pendingRefresh] in
            guard let provider = pendingRefresh?.provider else { return }
            if provider == .codex { await codex.refreshUsage() }
            else { await providers.refresh(provider) }
        }
    }

    @ViewBuilder private var details: some View {
        switch active {
        case .hardware(let readout): HardwareMetricDetails(model: monitor, readout: readout)
        case .metric(let metric): CodexMetricDetails(model: codex, metric: metric)
        case .provider(let provider): ProviderMetricDetails(model: providers, provider: provider)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let reading = readingTime {
                let full = reading.date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale))
                let short = Date.FormatStyle(date: Calendar.current.isDateInToday(reading.date) ? .omitted : .numeric,
                                             time: .standard, locale: locale)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(reading.title))
                    Text(verbatim: reading.date.formatted(short)).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .help(Text(verbatim: full))
            }
            Spacer(minLength: 0)
            if let provider = active.source {
                let busy = active.isRefreshing(codex: codex, providers: providers)
                UsageRefreshButton(title: "Refresh", refreshing: busy) { refresh(provider) }
                    .keyboardShortcut("r", modifiers: .command)
                    .help(busy ? Text("Refreshing…") : Text("Refresh"))
            }
            if let target = active.usageTarget {
                Button("Open Usage", systemImage: "chart.bar") { openUsage(target) }.help("Open Usage")
            } else if case .hardware(let readout) = active {
                Button("Open Monitor", systemImage: "waveform.path.ecg") { openMonitor(readout) }.help("Open Monitor")
            }
            Button("Settings…", systemImage: "gearshape", action: openSettings)
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings…")
        }
    }

    private var otherDetails: some View {
        let entries = MetricMenuEntry.choices(layout: codex.detailLayout, fiveHourAvailable: codex.readings.fiveHourAvailable)
        return Menu {
            ForEach(entries, id: \.self) { entry in
                switch entry {
                case .detail(let destination):
                    Button { choose(destination) } label: {
                        let title = Text(title(destination))
                        let name = destination.source == .codex ? Text("\(title) (Codex)") : title
                        if destination == active { Label { name } icon: { Image(systemName: "checkmark") } }
                        else { name }
                    }
                case .settings:
                    Button("Settings…", systemImage: "gearshape", action: openSettings)
                }
            }
            if active.source == nil {
                Divider()
                ForEach(ProviderMetricsModel.supported) { provider in
                    Button(provider.title) { choose(.provider(provider)) }
                }
            }
            Divider()
            Button("About Naveway", action: openAbout)
            Button("Quit Naveway") { NSApp.terminate(nil) }
        } label: {
            // AppKit also exposes the image description on the menu's accessibility cell.
            Label {
                Text("Other Details")
            } icon: {
                if let symbol = NSImage(systemSymbolName: "ellipsis.circle",
                                        accessibilityDescription: NavewayPreferences.shared.text("Other Details")) {
                    Image(nsImage: symbol)
                } else {
                    Image(systemName: "ellipsis.circle")
                }
            }
            .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help("Other Details").accessibilityLabel("Other Details")
        .fixedSize()
    }

    private func title(_ destination: MetricDestination) -> LocalizedStringKey {
        switch destination {
        case .metric(.todayTokens): "Token usage"
        case .metric(let metric): CodexMetricLabel.title(metric)
        case .hardware(let readout): LocalizedStringKey(readout.rawValue)
        case .provider(let provider): LocalizedStringKey(provider.title)
        }
    }

    private func choose(_ destination: MetricDestination) {
        if pendingRefresh?.provider != destination.source { pendingRefresh = nil }
        let provider = session.choose(destination, initial: initial)
        monitor.setDetailPopover(session.hardwareDemand(initial: initial), id: demandID)
        if let provider { refresh(provider) }
    }

    private func refresh(_ provider: AssistantProvider) {
        pendingRefresh = Refresh(provider: provider)
    }
}

struct ProviderMetricDetails: View {
    let model: ProviderMetricsModel
    let provider: AssistantProvider
    @Environment(\.locale) private var locale
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let result = model.readiness[provider]
        VStack(alignment: .leading, spacing: 10) {
            Text(provider.title).font(.headline)
            if let snapshot = result?.displaySnapshot(for: provider) {
                if provider == .cursor {
                    CursorAllowanceRows(snapshot: snapshot, showPeriod: true)
                } else {
                    LabeledContent("Cumulative local tokens", value: snapshot.totalTokens?.formatted(.number.locale(locale)) ?? "—")
                    LabeledContent("Sessions", value: snapshot.sessionCount?.formatted(.number.locale(locale)) ?? "—")
                }
                if snapshot.isPartial { Text("Partial coverage").font(.caption).foregroundStyle(.secondary) }
            } else if result?.status == .loading {
                if provider == .cursor { Text("Checking account…").foregroundStyle(.secondary) }
                else { Text("Reading local sessions…").foregroundStyle(.secondary) }
            } else {
                Text("No usage measurement is available.").foregroundStyle(.secondary)
            }
            if !model.autoRefresh(provider) {
                Label("Automatic refresh paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let reason = result?.message, !reason.isEmpty {
                Text(LocalizedStringKey(L10n.lookup(reason, language: preferences.language.codexMeterLanguage)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
