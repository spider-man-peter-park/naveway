import CodexMeterCore
import SwiftUI

struct UsageView: View {
    let reminders: QuotaReminders
    let codexMetrics: CodexMetricsModel
    let providerMetrics: ProviderMetricsModel

    private var source: Binding<AssistantProvider> {
        Binding(get: { providerMetrics.selected }, set: providerMetrics.select)
    }

    var body: some View {
        Form {
            Picker("Assistant", selection: source) {
                ForEach(AssistantProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            switch providerMetrics.selected {
            case .codex:
                CodexUsageSections(model: codexMetrics)
                CodexMenuSettings(model: codexMetrics)
                QuotaReminderSettings(reminders: reminders, fiveHourAvailable: codexMetrics.readings.fiveHourAvailable)
            case .cursor, .deepseekHarness:
                ProviderUsageSections(provider: providerMetrics.selected, model: providerMetrics)
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
        .onChange(of: providerMetrics.selected, initial: true) { _, selected in
            codexMetrics.setWorkspaceVisible(selected == .codex)
        }
        .onChange(of: codexMetrics.readings.fiveHourAvailable, initial: true) { _, available in
            reminders.applyWindowAvailability(available)
        }
        .onAppear { providerMetrics.setWorkspaceVisible(true) }
        .onDisappear {
            codexMetrics.setWorkspaceVisible(false)
            providerMetrics.setWorkspaceVisible(false)
        }
    }
}
