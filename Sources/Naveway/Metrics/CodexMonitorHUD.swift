import CodexMeterCore
import SwiftUI

struct CodexMonitorHUD: View {
    let model: CodexMetricsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Codex").font(.headline)
            LabeledContent("Today · local tokens") { localTokenCount }
            LabeledContent("Last valid response", value: responseSpeed)
            if !model.automaticLocalRefresh {
                Label("Local refresh paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let sample = model.readings.lastValidResponse, model.readings.logs?.hasUnmeasurableResponse == true {
                Text("Measured \(sample.completedAt.formatted(date: .abbreviated, time: .shortened)). Later response timing unavailable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let quota = model.readings.displayQuota {
                if let window = quota.fiveHour { quotaRow("5-hour account quota", window: window) }
                if let window = quota.weekly { quotaRow("7-day account quota", window: window) }
                CodexQuotaStatus(summary: model.quotaFocus(), compact: true)
            } else {
                LabeledContent("Account quota", value: "—")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var localTokenCount: Text {
        guard let usage = model.readings.logs?.todayUsage,
              let total = usage.displayTotal(at: model.now) else { return Text("—") }
        let count = TokenCountFormatter.compact(total)
        return usage.isPartial || usage.isBackfilling ? Text("\(count) (partial)") : Text(verbatim: count)
    }

    private var responseSpeed: String {
        guard let sample = model.readings.lastValidResponse else { return "—" }
        let rate = sample.tokensPerSecond.formatted(.number.precision(.fractionLength(0...1)))
        return rate + " TPS"
    }

    private func quotaRow(_ title: LocalizedStringKey, window: QuotaWindow) -> some View {
        LabeledContent(title) { Text("\(window.remainingPercentLabel) remaining") }
    }
}
