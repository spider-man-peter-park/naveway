import CodexMeterCore
import SwiftUI

enum MenuBarIndicator: Hashable {
    case metric(MetricStatusItemID)
    case thermal

    @MainActor func name(in preferences: NavewayPreferences) -> String {
        switch self {
        case .metric(.hardware(let readout)): preferences.text(readout.rawValue)
        case .metric(.codex(let metric)): "Codex · " + preferences.text(CodexMetricLabel.titleKey(metric))
        case .metric(.provider(let provider)): provider.title
        case .thermal: preferences.text("CPU temperature and fan speed")
        }
    }

    @MainActor func hideTitle(in preferences: NavewayPreferences) -> String {
        String(format: preferences.text("Hide %@ from Menu Bar"), name(in: preferences))
    }

    @MainActor func hide(monitor: MonitorModel, codex: CodexMetricsModel, providers: ProviderMetricsModel) {
        switch self {
        case .metric(.hardware(let readout)):
            if monitor.readoutInserted(readout) { monitor.setReadoutInserted(readout, false) }
        case .metric(.codex(let metric)):
            if codex.menuInserted(metric) { codex.setMenuInserted(metric, false) }
        case .metric(.provider(let provider)):
            providers.setInserted(provider, false)
        case .thermal:
            monitor.thermalMenu.setMenuInserted(false)
        }
    }
}

struct MenuBarPreferencesPane: View {
    let monitor: MonitorModel
    let codex: CodexMetricsModel
    let providers: ProviderMetricsModel
    @ObservedObject private var thermal: ThermalMenu
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var showingActive = false

    init(monitor: MonitorModel, codex: CodexMetricsModel, providers: ProviderMetricsModel) {
        self.monitor = monitor
        self.codex = codex
        self.providers = providers
        thermal = monitor.thermalMenu
    }

    var activeIndicators: [MenuBarIndicator] {
        let items = MetricStatusItemID.inserted(monitor: monitor, codex: codex, providers: providers)
        return items.map(MenuBarIndicator.metric) + (thermal.menuInserted ? [.thermal] : [])
    }

    var indicatorCount: Int { activeIndicators.count }

    var body: some View {
        let active = activeIndicators
        Form {
            Section {
                if active.isEmpty {
                    LabeledContent("Active indicators", value: "0")
                } else {
                    DisclosureGroup(isExpanded: $showingActive) {
                        ForEach(active, id: \.self) { indicator in
                            LabeledContent {
                                Button("Hide") {
                                    indicator.hide(monitor: monitor, codex: codex, providers: providers)
                                }
                                .accessibilityLabel(Text(verbatim: indicator.hideTitle(in: preferences)))
                            } label: {
                                Text(verbatim: indicator.name(in: preferences))
                            }
                        }
                    } label: {
                        LabeledContent("Active indicators", value: active.count.formatted())
                    }
                }
            } footer: {
                if !active.isEmpty {
                    Text("Expand the list to hide individual indicators. Use the switches below to show them again.")
                }
                Text("The Naveway menu stays available even when all indicators are hidden.")
            }
            Section("This Mac") {
                if !monitor.monitoringEnabled {
                    Text("Hardware indicators are hidden. Turn on hardware monitoring in Monitor to show your selections.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(MonitorReadout.allCases) { readout in
                    Toggle(LocalizedStringKey(readout.rawValue), isOn: Binding(
                        get: { monitor.readoutEnabled(readout) },
                        set: { monitor.setReadout(readout, enabled: $0) }
                    ))
                }
                Toggle("CPU temperature and fan speed", isOn: Binding(get: { thermal.enabled }, set: thermal.setEnabled))
                HardwareMenuSettings(model: monitor)
            }
            CodexMenuIndicators(model: codex)
            Section("Other assistants") {
                ForEach(ProviderMetricsModel.supported, id: \.self) { provider in
                    Toggle(provider.title, isOn: Binding(
                        get: { providers.isInserted(provider) },
                        set: { providers.setInserted(provider, $0) }
                    ))
                }
            }
        }
        .navewaySettingsForm()
    }
}
