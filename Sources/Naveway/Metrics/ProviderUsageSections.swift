import CodexMeterCore
import SwiftUI

struct ProviderCheckpointRow: Identifiable {
    let id: String
    var shortID: String { String(id.prefix(8)) }
    var label: String { "Session " + shortID }
    let updatedAt: Date?
    let tokens: Int?

    init(_ session: ProviderSessionUsage) {
        id = session.id
        updatedAt = session.updatedAt
        tokens = session.tokens
    }
}

struct CursorAllowanceRows: View {
    let snapshot: ProviderUsageSnapshot
    let showPeriod: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        let allowance = CursorAllowance(snapshot, locale: locale)
        let dateFormat = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
        if let used = allowance.used { LabeledContent("Allowance used", value: used) }
        if let remaining = allowance.remaining { LabeledContent("Allowance remaining", value: remaining) }
        if showPeriod, let period = snapshot.periodLabel {
            LabeledContent("Period") { Text(LocalizedStringKey(period)) }
        }
        if let cost = allowance.cost { LabeledContent("Included usage", value: cost) }
        if let limit = allowance.limit { LabeledContent("Included allowance", value: limit) }
        if let start = snapshot.periodStart { LabeledContent("Period start", value: start.formatted(dateFormat)) }
        if let end = snapshot.resetAt { LabeledContent("Resets", value: end.formatted(dateFormat)) }
    }
}

struct ProviderUsageSections: View {
    let provider: AssistantProvider
    let model: ProviderMetricsModel
    @Environment(\.locale) private var locale
    @ObservedObject private var preferences = NavewayPreferences.shared

    private var result: ProviderUsageResult? { model.readiness[provider] }
    private var loading: Bool { result?.status == .loading }
    private var dateFormat: Date.FormatStyle { .init(date: .abbreviated, time: .shortened, locale: locale) }

    var body: some View {
        Section {
            if let snapshot = result?.displaySnapshot(for: provider) {
                if provider == .cursor {
                    CursorAllowanceRows(snapshot: snapshot, showPeriod: false)
                } else {
                    LabeledContent("Total tokens", value: snapshot.totalTokens?.formatted(.number.locale(locale)) ?? "—")
                    LabeledContent("Input tokens (including cache)", value: snapshot.inputTokens?.formatted(.number.locale(locale)) ?? "—")
                    LabeledContent("Output tokens", value: snapshot.outputTokens?.formatted(.number.locale(locale)) ?? "—")
                    LabeledContent("Sessions", value: snapshot.sessionCount?.formatted(.number.locale(locale)) ?? "—")
                    if let cached = snapshot.cachedInputTokens {
                        LabeledContent("Cached input tokens", value: cached.formatted(.number.locale(locale)))
                    }
                    if let writes = snapshot.cacheWriteTokens {
                        LabeledContent("Cache-write tokens", value: writes.formatted(.number.locale(locale)))
                    }
                    if let seconds = snapshot.modelSeconds {
                        LabeledContent("Model seconds", value: seconds.formatted(.number.precision(.fractionLength(1)).locale(locale)))
                    }
                    if let rate = snapshot.decodeTokensPerSecond {
                        LabeledContent("Decode speed") {
                            Text("\(rate.formatted(.number.precision(.fractionLength(1)).locale(locale))) tokens/s")
                        }
                    }
                    if !snapshot.sessions.isEmpty {
                        DisclosureGroup("Local session details") {
                            ForEach(snapshot.sessions.map(ProviderCheckpointRow.init)) { session in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text("Session \(session.shortID)")
                                        if let date = session.updatedAt {
                                            Text(date.formatted(dateFormat)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let tokens = session.tokens {
                                        Text("\(tokens.formatted(.number.locale(locale))) tokens")
                                    } else { Text("—") }
                                }
                            }
                        }
                    }
                }
                if let count = snapshot.requestCount { LabeledContent("Reported requests", value: count.formatted(.number.locale(locale))) }
                if snapshot.isPartial { Text("Partial coverage").foregroundStyle(.secondary) }
                LabeledContent("Last checked", value: snapshot.sampledAt.formatted(dateFormat))
            }
            if let result, !result.message.isEmpty {
                Text(LocalizedStringKey(L10n.lookup(result.message, language: preferences.language.codexMeterLanguage)))
                    .foregroundStyle(.secondary)
            }
            Button(action: { Task { await model.refresh(provider) } }) {
                if loading {
                    Label("Checking…", systemImage: "hourglass")
                } else {
                    Label(LocalizedStringKey(provider == .cursor ? "Check Cursor account usage" : "Refresh local usage"),
                          systemImage: "arrow.clockwise")
                }
            }
            .disabled(loading)
        } header: {
            Text(sectionTitle)
        } footer: {
            if provider == .cursor {
                Text("Checking usage sends a request to Cursor with your existing Cursor sign-in.")
                if let reading = result?.displaySnapshot(for: provider), reading.costUSD != nil || reading.limitUSD != nil {
                    Text("Cursor reports these amounts in USD against your plan allowance. Check your invoice for charges.")
                }
            } else {
                Text("Cumulative counts from local DeepSeek Harness session checkpoints.")
            }
        }
    }

    private var sectionTitle: LocalizedStringKey {
        if provider == .deepseekHarness { return "Local session history" }
        switch result?.displaySnapshot(for: provider)?.periodLabel {
        case "Weekly": return "Weekly account allowance"
        case "Billing cycle": return "Billing-cycle account allowance"
        default: return "Account allowance"
        }
    }
}

struct ProviderUsageSettings: View {
    let provider: AssistantProvider
    let model: ProviderMetricsModel

    var body: some View {
        Section {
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
        } header: {
            Text("Provider Menu and Refresh")
        } footer: {
            Text("Change the appearance in Settings → Menu Bar → Codex Menu Bar → Appearance.")
        }
    }

}

struct ProviderMetricLabel: View {
    let model: ProviderMetricsModel
    let provider: AssistantProvider
    let appearance: CodexMetricsModel
    var describe: (String) -> Void = { _ in }
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let item = model.item(provider, language: preferences.language.codexMeterLanguage)
        CodexReadoutLabel(item: item, options: appearance.display, remaining: nil, provider: provider)
            .onChange(of: item.accessibilityLabel, initial: true) { _, description in describe(description) }
    }
}
