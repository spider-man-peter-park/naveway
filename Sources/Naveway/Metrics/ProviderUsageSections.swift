import CodexMeterCore
import SwiftUI

struct ProviderUsageSections: View {
    let provider: AssistantProvider
    @ViewState private var result: ProviderUsageResult?
    @ViewState private var refresh = 0
    @ViewState private var loading = false

    var body: some View {
        Section {
            if let snapshot = result?.snapshot {
                if provider == .cursor {
                    if let used = snapshot.usedPercent {
                        LabeledContent("Allowance used", value: SystemMetricsFormatter.percent(used))
                    }
                    if let cost = snapshot.costUSD {
                        LabeledContent("Included usage", value: cost.formatted(.currency(code: "USD")))
                    }
                    if let limit = snapshot.limitUSD {
                        LabeledContent("Included allowance", value: limit.formatted(.currency(code: "USD")))
                    }
                    if let end = snapshot.resetAt {
                        LabeledContent("Resets", value: end.formatted())
                    }
                } else {
                    LabeledContent("Total tokens", value: snapshot.totalTokens?.formatted() ?? "—")
                    LabeledContent("Input tokens", value: snapshot.inputTokens?.formatted() ?? "—")
                    LabeledContent("Output tokens", value: snapshot.outputTokens?.formatted() ?? "—")
                    LabeledContent("Sessions", value: snapshot.sessionCount?.formatted() ?? "—")
                    if let rate = snapshot.decodeTokensPerSecond {
                        LabeledContent("Decode speed",
                                       value: "\(rate.formatted(.number.precision(.fractionLength(1)))) tokens/s")
                    }
                }
                LabeledContent("Last checked", value: snapshot.sampledAt.formatted())
            }
            if let result {
                Text(result.message).foregroundStyle(.secondary)
            }
            Button(action: { refresh += 1 }) {
                if loading {
                    Label("Checking…", systemImage: "hourglass")
                } else {
                    Label(provider == .cursor ? "Check Cursor account usage" : "Refresh local usage",
                          systemImage: "arrow.clockwise")
                }
            }
            .disabled(loading)
        } header: {
            Text(sectionTitle)
        } footer: {
            if provider == .cursor {
                Text("Checking usage sends a request to Cursor with your existing Cursor sign-in.")
            } else {
                Text("Cumulative counts from local DeepSeek Harness session checkpoints.")
            }
        }
        .task(id: refresh) {
            guard provider != .cursor || refresh > 0 else { return }
            loading = true
            let next: ProviderUsageResult
            if provider == .cursor {
                next = await CursorUsageReader().readUsage()
            } else {
                next = await DeepSeekHarnessUsageReader().readUsage()
            }
            guard !Task.isCancelled else { return }
            result = next
            loading = false
        }
    }

    private var sectionTitle: String {
        if provider == .deepseekHarness { return "Local session history" }
        switch result?.snapshot?.periodLabel {
        case "Weekly": return "Weekly account allowance"
        case "Billing cycle": return "Billing-cycle account allowance"
        default: return "Account allowance"
        }
    }
}
