import CodexMeterCore
import SwiftUI

struct CodexQuotaStatus: View {
    let summary: FocusSummary
    var selectedMetric: MenuBarMetric?
    var compact = false
    @Environment(\.locale) private var locale

    var body: some View {
        let language = NavewayLanguage.system.identifier(preferred: [locale.identifier])
        let text = L10n.$languageOverride.withValue(AppLanguage(rawValue: language) ?? .english) {
            (title: summary.title, message: summary.message)
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label {
                    Group {
                        if summary.state == .paused { Text("Automatic account refresh paused") }
                        else { Text(verbatim: text.title) }
                    }.fontWeight(.medium)
                } icon: {
                    Image(systemName: summary.symbolName).foregroundStyle(tint)
                }
                if summary.state == .low || summary.state == .exhausted,
                   let metric = summary.limitingMetric, let window = summary.window {
                    Spacer(minLength: 0)
                    Text(LocalizedStringKey(metric == .weekly ? "7-day window" : "5-hour window"))
                    Text(verbatim: window.remainingPercentLabel).monospacedDigit()
                }
            }
            if !compact && summary.state != .ready && summary.state != .unavailable {
                Text(verbatim: text.message).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let selectedMetric, let metric = summary.limitingMetric, selectedMetric != metric,
                   summary.state == .low || summary.state == .exhausted, let reset = summary.window?.resetsAt {
                    LabeledContent(LocalizedStringKey(metric == .weekly ? "7-day reset" : "5-hour reset"),
                                   value: reset.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                }
            }
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch summary.state {
        case .ready: .green
        case .low: .orange
        case .exhausted: .red
        case .cached, .paused, .unavailable: .secondary
        }
    }
}
