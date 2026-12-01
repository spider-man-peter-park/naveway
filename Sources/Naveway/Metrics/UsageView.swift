import CodexMeterCore
import SwiftUI

struct UsageView: View {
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
            case .cursor, .deepseekHarness:
                ProviderUsageSections(provider: source)
                    .id(source)
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
    }
}
