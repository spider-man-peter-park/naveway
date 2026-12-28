import Charts
import CodexMeterCore
import SwiftUI

struct CodexTokenValue: View {
    let count: Int?
    @Environment(\.locale) private var locale

    var body: some View {
        if let count, count >= 0 {
            let exact = count.formatted(.number.locale(locale))
            Text(verbatim: TokenCountFormatter.compact(count))
                .help(exact)
                .accessibilityLabel(Text(verbatim: exact))
        } else {
            Text(verbatim: "—").accessibilityLabel("Unavailable")
        }
    }
}

struct CodexAccountUsageSection: View {
    let model: CodexMetricsModel
    var inPopover = false
    var reviewUsage: (() -> Void)?
    @Environment(\.locale) private var locale
    @ViewState private var selectedDay: String?
    @ViewState private var previewDay: String?

    var body: some View {
        if inPopover {
            VStack(alignment: .leading, spacing: 10) {
                Text("Account usage").font(.headline).accessibilityAddTraits(.isHeader)
                rows
                note.font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Section {
                rows
            } header: {
                Text("Account usage")
            } footer: {
                note
            }
        }
    }

    private var note: some View {
        Text("Account dates come from Codex and may lag. Today on this Mac is shown separately.")
    }

    private var rows: some View {
        Group {
            CodexSubscriptionSummary(account: model.accountInfo, checking: model.checkingAccount)
            if let account = model.accountInfo {
                if let buckets = account.dailyUsageBuckets, let series = TokenUsageSeries(buckets: buckets) {
                    LabeledContent("Latest reported account date", value: series.endDay)
                    accountChart(series)
                } else {
                    Text("Daily token totals were not reported.").foregroundStyle(.secondary)
                }
                if reviewUsage == nil, let summary = account.summary {
                    LabeledContent("Lifetime tokens") { CodexTokenValue(count: summary.lifetimeTokens) }
                    LabeledContent("Peak daily tokens") { CodexTokenValue(count: summary.peakDailyTokens) }
                    statistic("Current streak (days)", summary.currentStreakDays)
                    statistic("Longest streak (days)", summary.longestStreakDays)
                    statistic("Longest turn (seconds)", summary.longestRunningTurnSec)
                }
                if reviewUsage == nil, let buckets = account.dailyUsageBuckets, !buckets.isEmpty {
                    history(buckets)
                }
            } else if model.checkingAccount {
                Text("Checking account history…").foregroundStyle(.secondary)
            } else {
                Text("Account usage is unavailable.").foregroundStyle(.secondary)
            }
            if let error = model.accountError { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            if let reviewUsage {
                Button("Review token usage", systemImage: "arrow.right", action: reviewUsage)
            } else if !inPopover {
                Button(LocalizedStringKey(model.checkingAccount ? "Checking account history…" : "Check account usage"),
                       systemImage: "arrow.clockwise") {
                    Task { await model.refreshAccount() }
                }
                .disabled(model.checkingAccount)
            }
        }
    }

    private func statistic(_ title: LocalizedStringKey, _ value: Int?) -> some View {
        LabeledContent(title) {
            if let value { Text(value.formatted(.number.locale(locale))) }
            else { Text(verbatim: "—").accessibilityLabel("Unavailable") }
        }
    }

    private func accountChart(_ series: TokenUsageSeries) -> some View {
        let cursor = CodexChartSelection(ids: series.days.map(\.id), selection: $selectedDay, preview: $previewDay)
        let selected = cursor.current.flatMap { id in series.days.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Account dates \(series.startDay) to \(series.endDay)")
                .font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(series.days) { day in
                    if let tokens = day.tokens {
                        LineMark(x: .value("Account date", day.day), y: .value("Tokens", Double(tokens)),
                                 series: .value("Reported period", day.segment))
                        PointMark(x: .value("Account date", day.day), y: .value("Tokens", Double(tokens)))
                            .symbolSize(day.id == selected?.id ? 55 : 25)
                            .accessibilityLabel(day.day)
                            .accessibilityValue(tokens.formatted(.number.locale(locale)))
                    }
                }
                if let selected {
                    RuleMark(x: .value("Selected day", selected.day))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(.secondary)
                }
            }
            .chartXScale(domain: series.days.map(\.day))
            .chartYScale(domain: 0...max(1, Double(series.maximumTokens ?? 0) * 1.12))
            .chartXAxis {
                AxisMarks(values: series.days.map(\.day)) { value in
                    AxisValueLabel {
                        if let day = series.days.first(where: { $0.day == value.as(String.self) }) {
                            Text(verbatim: day.shortLabel)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let tick = value.as(Double.self), let count = Int(exactly: tick) {
                            Text(verbatim: TokenCountFormatter.compact(count))
                        }
                    }
                }
            }
            .chartLegend(.hidden)
            .frame(height: 150)
            .accessibilityLabel("Account token usage by reported day")
            .inspectableCodexChart(cursor, value: selectionLabel(selected))

            Picker("Inspect account date", selection: cursor.picker) {
                Text("No selection").tag(nil as String?)
                ForEach(series.days) { day in
                    Text(verbatim: day.day).tag(Optional(day.id))
                }
            }
            if let selected {
                LabeledContent("Account tokens") {
                    if let tokens = selected.tokens { CodexTokenValue(count: tokens) }
                    else { Text("Not reported") }
                }
                .font(.caption)
            }
            if series.hasMissingDays {
                Text("Gaps mark dates without reported totals. Reported zeroes appear on the baseline.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func selectionLabel(_ day: TokenUsageDay?) -> Text {
        guard let day else { return Text("No selection") }
        guard let tokens = day.tokens else { return Text("\(day.day), not reported") }
        return Text("\(day.day), \(tokens.formatted(.number.locale(locale))) tokens")
    }

    private func history(_ buckets: [AccountDailyUsageBucket]) -> some View {
        let days = buckets.sorted { $0.startDate > $1.startDate }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Reported daily history").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                historyRows(days, columns: 2).frame(minWidth: 420)
                historyRows(days, columns: 1)
            }
        }
    }

    private func historyRows(_ days: [AccountDailyUsageBucket], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: columns),
                  alignment: .leading, spacing: 6) {
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                LabeledContent {
                    CodexTokenValue(count: day.tokens)
                } label: {
                    Text(verbatim: day.startDate).monospacedDigit()
                }
                .font(.caption)
            }
        }
    }
}
