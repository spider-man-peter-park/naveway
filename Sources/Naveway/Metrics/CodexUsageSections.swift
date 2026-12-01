import Charts
import CodexMeterCore
import SwiftUI

struct CodexUsageSections: View {
    let model: CodexMetricsModel

    nonisolated static var codexHome: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private var logs: LogSnapshot? { model.readings.logs }

    var body: some View {
        Section {
            if let usage = logs?.todayUsage, let total = usage.displayTotal(at: Date()) {
                LabeledContent("Total tokens", value: total.formatted())
                LabeledContent("Input tokens", value: usage.input.formatted())
                LabeledContent("Output tokens", value: usage.output.formatted())
                LabeledContent("Responses", value: usage.responses.formatted())
            } else if logs == nil || logs?.todayUsage?.isBackfilling == true {
                ProgressView("Reading local sessions…").controlSize(.small)
            } else {
                Text("No readable Codex Desktop usage for today.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Today on this Mac")
        } footer: {
            if logs?.todayUsage?.isBackfilling == true {
                Text("Indexing recent sessions. Totals may increase as records are read.")
            } else if logs?.todayUsage?.isPartial == true {
                Text("Some local records could not be included in the estimate.")
            } else {
                Text("Estimated from Codex Desktop sessions in the current local day.")
            }
        }

        Section("Last valid response in local logs") {
            if let sample = model.readings.lastValidResponse {
                let speed = sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1)))
                LabeledContent("Effective output speed", value: "\(speed) tokens/s")
                LabeledContent("Completed", value: sample.completedAt.formatted())
                if logs?.hasUnmeasurableResponse == true {
                    Text("A newer response has no measurable timing.").foregroundStyle(.secondary)
                }
                if logs?.historyIsUnattributed == true {
                    Text("The session source is unknown and may be the Codex CLI.").foregroundStyle(.secondary)
                }
                DisclosureGroup("Recent measured responses") {
                    responseChart(model.readings.validResponses)
                    if logs?.historyBackfilling == true {
                        Text("More measurable responses may appear while local logs are indexed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No measurable response timing is available.").foregroundStyle(.secondary)
            }
        }

        Section {
            if let quota = model.readings.displayQuota {
                if let window = quota.fiveHour { quotaRow("5-hour window", window: window) }
                if let window = quota.weekly { quotaRow("Weekly window", window: window) }
                LabeledContent(model.quotaIsCached ? "Cached reading" : "Account checked", value: quota.updatedAt.formatted())
            }
            if let credits = (model.readings.accountQuota ?? logs?.cachedQuota)?.resetCredits {
                LabeledContent("Available reset credits", value: credits.availableCount.formatted())
                if let available = credits.credits?.filter({ $0.status.lowercased() == "available" }) {
                    ForEach(available) { credit in
                        if let expiry = credit.expiresAt {
                            LabeledContent(credit.title ?? credit.resetType, value: expiry.formatted())
                        }
                    }
                }
            }
            if let error = model.quotaError { Text(error).foregroundStyle(.secondary) }
            Button(model.checkingQuota ? "Checking account…" : "Check Codex account quota", systemImage: "arrow.clockwise") {
                Task { await model.refresh(.weekly) }
            }
            .disabled(model.checkingQuota)
        } header: {
            Text("Plan limits")
        } footer: {
            Text("Check the account to request current limits using your Codex sign-in.")
        }

        Section("Account usage") {
            if let account = model.accountInfo {
                if let plan = account.planType { LabeledContent("Plan", value: plan) }
                if let summary = account.summary {
                    statsRow("Lifetime tokens", summary.lifetimeTokens)
                    statsRow("Peak daily tokens", summary.peakDailyTokens)
                    statsRow("Current streak (days)", summary.currentStreakDays)
                    statsRow("Longest streak (days)", summary.longestStreakDays)
                    statsRow("Longest turn (seconds)", summary.longestRunningTurnSec)
                }
                if let buckets = account.dailyUsageBuckets, let series = TokenUsageSeries(buckets: buckets) {
                    chart(series)
                    DisclosureGroup("Reported daily history") {
                        ForEach(buckets.sorted { $0.startDate > $1.startDate }) { bucket in
                            LabeledContent(bucket.startDate, value: bucket.tokens.formatted())
                        }
                    }
                }
                LabeledContent(account.isStale ? "Last successful account check" : "Account checked",
                               value: account.updatedAt.formatted())
            }
            if let error = model.accountError { Text(error).foregroundStyle(.secondary) }
            Button(model.checkingAccount ? "Checking account history…" : "Check account usage", systemImage: "arrow.clockwise") {
                Task { await model.refreshAccount() }
            }
            .disabled(model.checkingAccount)
        }
    }

    private func quotaRow(_ title: String, window: QuotaWindow) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing) {
                Text("\(SystemMetricsFormatter.percent(window.remainingPercent)) remaining")
                if let reset = window.resetsAt {
                    Text("Reset time · \(reset.formatted())").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func statsRow(_ title: String, _ value: Int?) -> some View {
        if let value { LabeledContent(title, value: value.formatted()) }
    }

    private func chart(_ series: TokenUsageSeries) -> some View {
        Chart(series.days) { day in
            if let tokens = day.tokens {
                BarMark(x: .value("Account date", day.shortLabel), y: .value("Tokens", tokens))
            }
        }
        .chartXScale(domain: series.days.map(\.shortLabel))
        .frame(height: 150)
        .chartYAxis { AxisMarks(position: .leading) }
        .accessibilityLabel("Account token usage by reported day")
    }

    private func responseChart(_ samples: [TPSSample]) -> some View {
        Chart(samples) { sample in
            LineMark(x: .value("Completed", sample.completedAt),
                     y: .value("Tokens per second", sample.tokensPerSecond))
            PointMark(x: .value("Completed", sample.completedAt),
                      y: .value("Tokens per second", sample.tokensPerSecond))
                .accessibilityLabel(Text(sample.completedAt.formatted()))
                .accessibilityValue(Text(sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1))) + " TPS"))
        }
        .frame(height: 140)
        .chartYAxis { AxisMarks(position: .leading) }
        .accessibilityLabel("Measured local Codex response speeds")
    }
}
