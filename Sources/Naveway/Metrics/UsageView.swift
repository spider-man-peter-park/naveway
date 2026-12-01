import CodexMeterCore
import SwiftUI

struct UsageView: View {
    let reminders: QuotaReminders
    let codexMetrics: CodexMetricsModel
    @ViewState private var source = AssistantProvider.codex

    var body: some View {
        Form {
            Picker("Assistant", selection: $source) {
                ForEach(AssistantProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            switch source {
            case .codex:
                CodexUsageSections(model: codexMetrics)
                CodexMenuSettings(model: codexMetrics)
                QuotaReminderSettings(reminders: reminders, fiveHourAvailable: codexMetrics.readings.fiveHourAvailable)
            case .cursor, .deepseekHarness:
                ProviderUsageSections(provider: source)
                    .id(source)
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
        .onChange(of: source, initial: true) { _, selected in
            codexMetrics.setWorkspaceVisible(selected == .codex)
        }
        .onDisappear { codexMetrics.setWorkspaceVisible(false) }
    }
}
