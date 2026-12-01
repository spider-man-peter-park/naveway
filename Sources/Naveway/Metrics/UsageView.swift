import CodexMeterCore
import SwiftUI

struct UsageView: View {
    let reminders: QuotaReminders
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
                CodexUsageSections()
                QuotaReminderSettings(reminders: reminders)
            case .cursor, .deepseekHarness:
                ProviderUsageSections(provider: source)
                    .id(source)
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
    }
}
