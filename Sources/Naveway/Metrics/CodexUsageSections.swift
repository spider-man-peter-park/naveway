import CodexMeterCore
import SwiftUI

enum CodexLocalUsageReading {
    case indexing
    case unavailable
    case measured(LocalDayUsage, total: Int)

    init(logs: LogSnapshot?, now: Date) {
        guard let logs else { self = .indexing; return }
        guard let usage = logs.todayUsage, usage.matches(now) else { self = .unavailable; return }
        if let total = usage.displayTotal(at: now) {
            self = .measured(usage, total: total)
        } else {
            self = usage.isBackfilling ? .indexing : .unavailable
        }
    }
}

struct CodexLocalRefreshControl: View {
    let model: CodexMetricsModel

    var body: some View {
        if !model.automaticLocalRefresh {
            ViewThatFits(in: .horizontal) {
                HStack { controls }
                VStack(alignment: .leading, spacing: 6) { controls }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Label("Local refresh paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
        Button("Refresh local usage", systemImage: "arrow.clockwise") {
            Task { await model.refreshLocal() }
        }
        .disabled(model.checkingLocal)
    }
}

struct CodexLocalUsageSection: View {
    let model: CodexMetricsModel
    var inPopover = false
    @Environment(\.locale) private var locale

    var body: some View {
        let reading = CodexLocalUsageReading(logs: model.readings.logs, now: model.now)
        if inPopover {
            VStack(alignment: .leading, spacing: 10) {
                heading.font(.headline).accessibilityAddTraits(.isHeader)
                rows(reading)
                note(reading).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Section {
                rows(reading)
            } header: {
                heading
            } footer: {
                note(reading)
            }
        }
    }

    private var heading: some View {
        Label("Today on this Mac", systemImage: DetailSection.today.symbol)
    }

    @ViewBuilder private func rows(_ reading: CodexLocalUsageReading) -> some View {
        switch reading {
        case .measured(let usage, let total):
            LabeledContent("Total tokens") { CodexTokenValue(count: total) }
            LabeledContent("Input tokens") { CodexTokenValue(count: usage.input) }
            LabeledContent("Output tokens") { CodexTokenValue(count: usage.output) }
            LabeledContent("Usage records", value: usage.responses.formatted(.number.locale(locale)))
        case .indexing:
            if model.automaticLocalRefresh || model.checkingLocal {
                ProgressView("Reading local sessions…").controlSize(.small)
            } else if model.readings.logs != nil {
                Text("Local totals are incomplete. Refresh to continue.").foregroundStyle(.secondary)
            }
        case .unavailable:
            Text("No readable Codex Desktop usage for today.").foregroundStyle(.secondary)
        }
        CodexLocalRefreshControl(model: model)
    }

    @ViewBuilder private func note(_ reading: CodexLocalUsageReading) -> some View {
        switch reading {
        case .measured(let usage, _) where usage.isBackfilling:
            if model.automaticLocalRefresh || model.checkingLocal {
                Text("Indexing recent sessions. Totals may increase as records are read.")
            } else {
                Text("Local totals are incomplete. Refresh to continue.")
            }
        case .measured(let usage, _) where usage.isPartial || !usage.logsAvailable:
            Text("Some local records could not be included in the estimate.")
        default:
            Text("Estimated from Codex Desktop sessions in the current local day.")
        }
    }
}

struct CodexUsageSections: View {
    let model: CodexMetricsModel
    @Environment(\.locale) private var locale

    nonisolated static var codexHome: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    let section: UsageSection
    let navigate: (UsageSection) -> Void

    var body: some View {
        switch section {
        case .overview:
            CodexUsageOverview(model: model, navigate: navigate)
        case .tokens:
            CodexLocalUsageSection(model: model)
            CodexAccountUsageSection(model: model)
        case .responses:
            Section("Last valid response in local logs") { CodexResponseDetails(model: model) }
        case .limits:
            limits
        case .settings:
            CodexMenuSettings(model: model)
            QuotaReminderSettings(reminders: model.reminders)
        }
    }

    @ViewBuilder private var limits: some View {
        Section {
            CodexSubscriptionSummary(account: model.accountInfo, checking: model.checkingAccount)
            if let quota = model.readings.displayQuota {
                CodexQuotaStatus(summary: model.quotaFocus())
                if let window = quota.fiveHour { quotaRow("5-hour window", window: window) }
                if let window = quota.weekly { quotaRow("7-day window", window: window) }
                CodexQuotaReadingDate(snapshot: quota, cached: model.quotaIsCached)
            } else if model.checkingQuota {
                Text("Checking plan limits…").foregroundStyle(.secondary)
            } else {
                Text("Quota is unavailable. Refresh to check the account.").foregroundStyle(.secondary)
            }
            if !model.checkingQuota, let error = model.quotaError { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            Button(LocalizedStringKey(model.checkingQuota ? "Checking account…" : "Check Codex account quota"),
                   systemImage: "arrow.clockwise") {
                Task { await model.refresh(.weekly) }
            }
            .disabled(model.checkingQuota)
        } header: {
            Text("Plan limits")
        } footer: {
            Text("Check the account to request current limits using your Codex sign-in.")
        }

        Section("Reset credits") {
            CodexResetCreditsDetails(model: model)
        }
    }

    private func quotaRow(_ title: LocalizedStringKey, window: QuotaWindow) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing) {
                Text("\(window.remainingPercentLabel) remaining")
                if let reset = window.resetsAt {
                    let timestamp = reset.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
                    Text("Reset time · \(timestamp)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

}
