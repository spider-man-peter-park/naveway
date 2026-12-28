import CodexMeterCore
import SwiftUI

struct CodexUsageOverview: View {
    let model: CodexMetricsModel
    let navigate: (UsageSection) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        Section("Plan limits") {
            let quota = model.readings.displayQuota
            if model.checkingQuota && quota == nil {
                Text("Checking plan limits…").foregroundStyle(.secondary)
            } else {
                CodexQuotaStatus(summary: model.quotaFocus())
            }
            if model.readings.fiveHourAvailable != false {
                quotaLink("5-hour window", symbol: "clock", window: quota?.fiveHour)
            }
            quotaLink("7-day window", symbol: "calendar", window: quota?.weekly)
            if let quota { CodexQuotaReadingDate(snapshot: quota, cached: model.quotaIsCached) }
            if !model.checkingQuota, let error = model.quotaError { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
        }
        Section("Today on this Mac") {
            let reading = CodexLocalUsageReading(logs: model.readings.logs, now: model.now)
            link("Total tokens", symbol: DetailSection.today.symbol, to: .tokens) {
                if case .measured(_, let total) = reading {
                    CodexTokenValue(count: total)
                } else {
                    unavailable
                }
            }
            switch reading {
            case .indexing:
                if model.automaticLocalRefresh || model.checkingLocal {
                    ProgressView("Reading local sessions…").controlSize(.small)
                }
            case .unavailable:
                note("No readable Codex Desktop usage for today.")
            case .measured(let usage, _):
                if usage.isBackfilling && !model.automaticLocalRefresh && !model.checkingLocal {
                    note("Local totals are incomplete. Refresh to continue.")
                } else if usage.isBackfilling { note("Indexing recent sessions. Totals may increase as records are read.") }
                else if usage.isPartial || !usage.logsAvailable { note("Some local records could not be included in the estimate.") }
            }
            CodexLocalRefreshControl(model: model)
        }
        Section("Last valid response in local logs") {
            let sample = model.readings.lastValidResponse
            link("Last valid response", symbol: "bolt", to: .responses) {
                if let sample {
                    let speed = sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1)).locale(locale))
                    Text(verbatim: speed + " TPS")
                } else {
                    unavailable
                }
            }
            if let sample {
                LabeledContent("Completed", value: sample.completedAt.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale)))
                    .font(.caption).foregroundStyle(.secondary)
                if sample.isEstimated { note("Timing is estimated from local logs.") }
                if model.readings.logs?.hasUnmeasurableResponse == true { note("A newer response has no measurable timing.") }
                if model.readings.logs?.historyIsUnattributed == true { note("The session source is unknown and may be the Codex CLI.") }
            } else {
                note("No completed response with timing yet.")
            }
        }
        CodexAccountUsageSection(model: model, reviewUsage: { navigate(.tokens) })
    }

    private var unavailable: some View {
        Text(verbatim: "—").accessibilityLabel("Unavailable")
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func quotaLink(_ title: LocalizedStringKey, symbol: String, window: QuotaWindow?) -> some View {
        link(title, symbol: symbol, to: .limits) {
            if let window {
                Text("\(window.remainingPercentLabel) remaining")
            } else if model.readings.displayQuota != nil {
                Text("Not reported").foregroundStyle(.secondary)
            } else {
                unavailable
            }
        }
    }

    private func link<Value: View>(_ title: LocalizedStringKey, symbol: String, to section: UsageSection,
                                   @ViewBuilder value: () -> Value) -> some View {
        let content = value()
        return Button { navigate(section) } label: {
            HStack(spacing: 10) {
                Label(title, systemImage: symbol)
                Spacer()
                content
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
