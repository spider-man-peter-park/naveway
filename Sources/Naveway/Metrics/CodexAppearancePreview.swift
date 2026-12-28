import CodexMeterCore
import SwiftUI

struct CodexQuotaLabelEditor: View {
    let model: CodexMetricsModel
    @FocusState private var editing: Bool
    @ViewState private var pendingSpace = false

    private var field: Binding<String> {
        Binding(get: {
            let value = DisplayOptions.sanitizeQuotaLabel(model.display.customQuotaLabel)
            return pendingSpace ? value + " " : value
        }, set: { text in
            model.setCustomQuotaLabel(text)
            let saved = model.display.customQuotaLabel
            // Keep a space between words while typing without persisting trailing whitespace.
            pendingSpace = text.last?.isWhitespace == true && !saved.isEmpty && saved.count < 12
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Custom quota label", text: field)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .focused($editing)
                .onSubmit { pendingSpace = false }
                .onChange(of: editing) { if !editing { pendingSpace = false } }
            Text("Up to 12 characters. A blank label displays AI.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct CodexAppearancePreview: View {
    let options: DisplayOptions
    let includesFiveHour: Bool
    @ObservedObject private var preferences = NavewayPreferences.shared

    struct Example: Identifiable {
        let item: MenuBarItem
        let remaining: Double?
        var id: MenuBarMetric { item.metric }
    }

    static func examples(_ options: DisplayOptions, includesFiveHour: Bool, language: AppLanguage) -> [Example] {
        var sample = options
        sample.showFiveHour = includesFiveHour
        sample.showWeekly = true
        sample.showTPS = true
        sample.showTodayTokens = true
        sample.showCPU = false
        sample.showGPU = false
        sample.showRAM = false
        sample.showNetworkUpload = false
        sample.showNetworkDownload = false
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let short = QuotaWindow(usedPercent: 18, windowDurationMins: 300, resetsAt: now.addingTimeInterval(134 * 60))
        let week = QuotaWindow(usedPercent: 39, windowDurationMins: 10_080, resetsAt: now.addingTimeInterval(104 * 3600))
        let quota = QuotaSnapshot(fiveHour: includesFiveHour ? short : nil, weekly: week, updatedAt: now, source: .appServer)
        let response = TPSSample(id: "example", model: nil, outputTokens: 147, reasoningTokens: 0,
                                 elapsedSeconds: 2, completedAt: now)
        let usage = LocalDayUsage(dayStart: Calendar.current.startOfDay(for: now),
                                  timeZoneIdentifier: Calendar.current.timeZone.identifier,
                                  input: 65_000_000, output: 4_200_000, responses: 24, updatedAt: now,
                                  hasDesktopLogs: true)
        return L10n.$languageOverride.withValue(language) {
            MenuBarFormatter.items(quota: quota, sample: response, options: sample, todayUsage: usage, now: now).map { item in
                let remaining: Double? = switch item.metric {
                case .fiveHour: short.remainingPercent
                case .weekly: week.remainingPercent
                default: nil
                }
                return Example(item: item, remaining: remaining)
            }
        }
    }

    static func providerExample(_ provider: AssistantProvider, language: AppLanguage) -> MenuBarItem {
        let scope: ProviderUsageScope = provider == .cursor ? .accountPeriod : .localSessions
        var snapshot = ProviderUsageSnapshot(provider: provider, scope: scope,
                                             sampledAt: Date(timeIntervalSince1970: 1_750_000_000))
        if provider == .cursor { snapshot.usedPercent = 28 }
        if provider == .deepseekHarness { snapshot.totalTokens = 3_600_000 }
        let result = ProviderUsageResult(provider: provider, status: .ready, snapshot: snapshot, message: "")
        return L10n.$languageOverride.withValue(language) {
            MenuBarFormatter.providerItem(result, autoRefresh: true)
        }
    }

    var body: some View {
        let samples = Self.examples(options, includesFiveHour: includesFiveHour, language: preferences.language.codexMeterLanguage)
        VStack(alignment: .leading, spacing: 8) {
            Text("Menu Bar Examples").font(.headline)
            Text("Sample values only. Your visible indicators stay unchanged.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(samples) { example in
                row(Text(CodexMetricLabel.title(example.id)), item: example.item, remaining: example.remaining)
            }
            Text("Font, color, spacing and background also apply to Cursor and DeepSeek Harness.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(ProviderMetricsModel.supported, id: \.self) { provider in
                let item = Self.providerExample(provider, language: preferences.language.codexMeterLanguage)
                row(Text(verbatim: provider.title), item: item, remaining: nil, provider: provider)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ title: Text, item: MenuBarItem, remaining: Double?, provider: AssistantProvider? = nil) -> some View {
        let label = CodexReadoutLabel(item: item, options: options, remaining: remaining, provider: provider)
            .help(item.accessibilityLabel)
        return ViewThatFits(in: .horizontal) {
            HStack {
                title.fixedSize()
                Spacer(minLength: 12)
                label
            }
            VStack(alignment: .leading, spacing: 3) {
                title
                label
            }
        }
    }
}
