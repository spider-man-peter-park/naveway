import CodexMeterCore
import SwiftUI

struct ProviderCheckpointRow: Identifiable {
    let id: String
    let label: String
    let updatedAt: Date?
    let tokens: Int?

    init(_ session: ProviderSessionUsage) {
        id = session.id
        label = "Session " + String(session.id.prefix(8))
        updatedAt = session.updatedAt
        tokens = session.tokens
    }
}

struct ProviderUsageSections: View {
    let provider: AssistantProvider
    let model: ProviderMetricsModel

    private var result: ProviderUsageResult? { model.readiness[provider] }
    private var loading: Bool { result?.status == .loading }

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
                    if let start = snapshot.periodStart {
                        LabeledContent("Period start", value: start.formatted())
                    }
                    if let end = snapshot.resetAt {
                        LabeledContent("Resets", value: end.formatted())
                    }
                } else {
                    LabeledContent("Total tokens", value: snapshot.totalTokens?.formatted() ?? "—")
                    LabeledContent("Input tokens (including cache)", value: snapshot.inputTokens?.formatted() ?? "—")
                    LabeledContent("Output tokens", value: snapshot.outputTokens?.formatted() ?? "—")
                    LabeledContent("Sessions", value: snapshot.sessionCount?.formatted() ?? "—")
                    if let cached = snapshot.cachedInputTokens {
                        LabeledContent("Cached input tokens", value: cached.formatted())
                    }
                    if let writes = snapshot.cacheWriteTokens {
                        LabeledContent("Cache-write tokens", value: writes.formatted())
                    }
                    if let seconds = snapshot.modelSeconds {
                        LabeledContent("Model seconds", value: seconds.formatted(.number.precision(.fractionLength(1))))
                    }
                    if let rate = snapshot.decodeTokensPerSecond {
                        LabeledContent("Decode speed",
                                       value: "\(rate.formatted(.number.precision(.fractionLength(1)))) tokens/s")
                    }
                    if !snapshot.sessions.isEmpty {
                        DisclosureGroup("Local session details") {
                            ForEach(snapshot.sessions.map(ProviderCheckpointRow.init)) { session in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(session.label)
                                        if let date = session.updatedAt {
                                            Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text(session.tokens.map { $0.formatted() + " tokens" } ?? "—")
                                }
                            }
                        }
                    }
                }
                if let count = snapshot.requestCount { LabeledContent("Reported requests", value: count.formatted()) }
                if snapshot.isPartial { Text("Partial coverage").foregroundStyle(.secondary) }
                LabeledContent("Last checked", value: snapshot.sampledAt.formatted())
            }
            if let result, !result.message.isEmpty {
                Text(result.message).foregroundStyle(.secondary)
            }
            Button(action: { Task { await model.refresh(provider) } }) {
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
        Section("Provider Menu and Refresh") {
            Toggle("Show \(provider.title) in the menu bar", isOn: Binding(
                get: { model.isInserted(provider) }, set: { model.setInserted(provider, $0) }
            ))
            Toggle("Automatic \(provider.title) refresh", isOn: Binding(
                get: { model.autoRefresh(provider) }, set: { model.setAutoRefresh(provider, $0) }
            ))
            let interval = Binding(get: { model.interval(provider) }, set: { model.setInterval(provider, $0) })
            if provider == .cursor {
                Stepper("Check every \(model.interval(provider) / 60) minutes", value: interval, in: 60...3600, step: 60)
            } else {
                Stepper("Read every \(model.interval(provider)) seconds", value: interval, in: 5...300, step: 5)
            }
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


struct ProviderMetricLabel: View {
    let model: ProviderMetricsModel
    let provider: AssistantProvider

    var body: some View {
        let item = model.item(provider)
        Label(item.title, systemImage: item.symbolName ?? "chart.bar")
            .monospacedDigit()
            .accessibilityLabel(item.accessibilityLabel)
            .help(item.accessibilityLabel)
    }
}
