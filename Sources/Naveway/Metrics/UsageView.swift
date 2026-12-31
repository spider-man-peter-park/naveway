import CodexMeterCore
import SwiftUI

enum UsageSection: String, CaseIterable {
    case overview = "Overview"
    case limits = "Plan limits"
    case tokens = "Token usage"
    case responses = "Response speed"
    case settings = "Settings"

    static func choices(for provider: AssistantProvider) -> [Self] {
        provider == .codex ? allCases : [.overview, .settings]
    }
}

struct UsageTarget: Hashable {
    let provider: AssistantProvider
    let section: UsageSection

    static let quotaNotification = Self(provider: .codex, section: .limits)
}

extension MetricDestination {
    var usageTarget: UsageTarget? {
        switch self {
        case .hardware: nil
        case .metric(.weekly), .metric(.fiveHour): UsageTarget(provider: .codex, section: .limits)
        case .metric(.todayTokens): UsageTarget(provider: .codex, section: .tokens)
        case .metric(.tps): UsageTarget(provider: .codex, section: .responses)
        case .metric(let metric): metric.isSystemMetric ? nil : UsageTarget(provider: .codex, section: .overview)
        case .provider(let provider): UsageTarget(provider: provider, section: .overview)
        }
    }
}

struct UsageView: View {
    let codexMetrics: CodexMetricsModel
    let providerMetrics: ProviderMetricsModel
    @ViewState private var workspaceVisible = false

    private var source: Binding<AssistantProvider> {
        Binding(get: { providerMetrics.selected }, set: providerMetrics.select)
    }

    private var sectionPicker: some View {
        Picker("Usage section", selection: Binding(
            get: { providerMetrics.workspaceSection }, set: providerMetrics.showUsageSection
        )) {
            ForEach(UsageSection.choices(for: providerMetrics.selected), id: \.self) { section in
                Text(LocalizedStringKey(section.rawValue)).tag(section)
            }
        }
    }

    var body: some View {
        let section = providerMetrics.workspaceSection
        let provider = providerMetrics.selected
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("Assistant", selection: source) {
                        ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    Spacer()
                    if provider == .codex {
                        let busy = codexMetrics.refreshingUsage || codexMetrics.checkingLocal
                            || codexMetrics.checkingAccount || codexMetrics.checkingQuota
                        UsageRefreshButton(title: "Refresh Codex Usage", refreshing: busy) {
                            Task { await codexMetrics.refreshUsage() }
                        }
                        .help("Refresh local usage, account history and plan limits")
                    }
                }
                ViewThatFits(in: .horizontal) {
                    sectionPicker.pickerStyle(.segmented).labelsHidden().fixedSize()
                    sectionPicker.pickerStyle(.menu)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            Form {
                if provider == .codex {
                    CodexUsageSections(model: codexMetrics, section: section, navigate: providerMetrics.showUsageSection)
                } else if section == .settings {
                    ProviderUsageSettings(provider: provider, model: providerMetrics)
                } else {
                    ProviderUsageSections(provider: provider, model: providerMetrics)
                }
            }
            .monospacedDigit()
            .liveGroupedFormStyle()
            .id(UsageTarget(provider: provider, section: section))
        }
        .onChange(of: providerMetrics.selected) { _, selected in
            codexMetrics.setWorkspaceVisible(workspaceVisible && selected == .codex)
        }
        .background {
            MetricMenuPresentation { visibility in
                workspaceVisible = visibility.visible
                codexMetrics.setWorkspaceVisible(visibility.visible && providerMetrics.selected == .codex)
                providerMetrics.setWorkspaceVisible(visibility.visible)
            }
        }
    }
}
