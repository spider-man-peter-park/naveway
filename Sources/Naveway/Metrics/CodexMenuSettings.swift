import CodexMeterCore
import SwiftUI

struct CodexMenuSettings: View {
    let model: CodexMetricsModel
    @ViewState private var presentation = false
    @ViewState private var cadence = false

    var body: some View {
        Section("Codex Menu Bar") {
            ForEach(CodexMetricsModel.menuMetrics, id: \.self) { metric in
                if metric != .fiveHour || model.readings.fiveHourAvailable != false {
                    Toggle(CodexMetricLabel.title(metric), isOn: Binding(
                        get: { model.menuInserted(metric) },
                        set: { model.setMenuInserted(metric, $0) }
                    ))
                }
            }
            DisclosureGroup("Appearance", isExpanded: $presentation) {
                Menu("Apply Preset") {
                    Button("Minimal") { model.applyPreset(.minimal) }
                    Button("Balanced") { model.applyPreset(.balanced) }
                    Button("Elegant") { model.applyPreset(.elegant) }
                }
                Picker("Quota label", selection: display(\.quotaLabelStyle)) {
                    Text("AI").tag(QuotaLabelStyle.ai)
                    Text("5h / 7d").tag(QuotaLabelStyle.window)
                    Text("Window icon").tag(QuotaLabelStyle.icon)
                    Text("Naveway icon").tag(QuotaLabelStyle.gpt)
                    Text("Custom").tag(QuotaLabelStyle.custom)
                    Text("None").tag(QuotaLabelStyle.none)
                }
                if model.display.quotaLabelStyle == .custom {
                    TextField("Custom quota label", text: display(\.customQuotaLabel))
                }
                Toggle("Percent sign", isOn: display(\.showPercentSign))
                Toggle("Reset countdown", isOn: display(\.showCountdown))
                if model.display.showCountdown {
                    Picker("Countdown format", selection: display(\.countdownStyle)) {
                        Text("Compact").tag(CountdownStyle.compact)
                        Text("Clock").tag(CountdownStyle.clock)
                    }
                    Picker("Countdown separator", selection: display(\.countdownSeparator)) {
                        Text("Space").tag(CountdownSeparator.space)
                        Text("Dot").tag(CountdownSeparator.dot)
                        Text("Slash").tag(CountdownSeparator.slash)
                        Text("Parentheses").tag(CountdownSeparator.parentheses)
                    }
                }
                Toggle("TPS label", isOn: display(\.showTPSLabel))
                Toggle("TPS icon", isOn: display(\.showTPSIcon))
                Toggle("Token label", isOn: display(\.showTodayTokensLabel))
                Picker("TPS layout", selection: display(\.tpsLayout)) {
                    Text("Inline").tag(MenuBarTPSLayout.inline)
                    Text("Stacked").tag(MenuBarTPSLayout.stacked)
                }
                Picker("TPS precision", selection: display(\.tpsDecimals)) {
                    Text("Whole number").tag(0)
                    Text("One decimal").tag(1)
                }
                Stepper("Font size \(Int(model.display.normalizedFontSize)) pt",
                        value: display(\.fontSize), in: 9...16, step: 1)
                Picker("Font design", selection: display(\.fontDesign)) {
                    Text("System").tag(MenuBarFontDesign.system)
                    Text("Rounded").tag(MenuBarFontDesign.rounded)
                    Text("Monospaced").tag(MenuBarFontDesign.monospaced)
                }
                Picker("Weight", selection: display(\.fontWeight)) {
                    Text("Regular").tag(MenuBarFontWeight.regular)
                    Text("Medium").tag(MenuBarFontWeight.medium)
                    Text("Semibold").tag(MenuBarFontWeight.semibold)
                }
                Picker("Color", selection: display(\.colorStyle)) {
                    Text("Adaptive").tag(MenuBarColorStyle.adaptive)
                    Text("Monochrome").tag(MenuBarColorStyle.monochrome)
                    Text("Blue").tag(MenuBarColorStyle.blue)
                    Text("Teal").tag(MenuBarColorStyle.teal)
                    Text("Purple").tag(MenuBarColorStyle.purple)
                }
                Picker("Spacing", selection: display(\.spacing)) {
                    Text("Compact").tag(MenuBarSpacing.compact)
                    Text("Comfortable").tag(MenuBarSpacing.comfortable)
                }
                Toggle("Capsule background", isOn: Binding(
                    get: { model.display.itemStyle == .capsule },
                    set: { model.updateDisplay(\.itemStyle, to: $0 ? .capsule : .plain) }
                ))
            }
        }

        Section {
            Toggle("Automatic Account Refresh", isOn: Binding(
                get: { model.automaticRefresh }, set: model.setAutomaticRefresh
            ))
            DisclosureGroup("Refresh intervals", isExpanded: $cadence) {
                Stepper("Local activity every \(model.refresh.logInterval.formatted()) seconds",
                        value: refresh(\.logSeconds), in: 1...30, step: 1)
                Stepper("Menu clock every \(Int(model.refresh.displayInterval)) seconds",
                        value: refresh(\.displaySeconds), in: 5...300, step: 5)
                Stepper("Quota every \(Int(model.refresh.quotaInterval / 60)) minutes",
                        value: refresh(\.quotaSeconds), in: 60...3600, step: 60)
                Stepper("Account history every \(Int(model.refresh.accountInterval / 60)) minutes",
                        value: refresh(\.accountSeconds), in: 300...86400, step: 300)
            }
        } header: {
            Text("Codex Refresh")
        } footer: {
            Text("Automatic account checks use the current Codex sign-in, including after wake or reconnection. This setting applies only to the active Codex home. Manual checks and separately enabled notifications remain available.")
        }
    }

    private func display<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>) -> Binding<Value> {
        Binding(get: { model.display[keyPath: keyPath] }, set: { model.updateDisplay(keyPath, to: $0) })
    }

    private func refresh<Value>(_ keyPath: WritableKeyPath<RefreshOptions, Value>) -> Binding<Value> {
        Binding(get: { model.refresh[keyPath: keyPath] }, set: { model.updateRefresh(keyPath, to: $0) })
    }
}

struct CodexMetricLabel: View {
    let model: CodexMetricsModel
    let metric: MenuBarMetric

    var body: some View {
        if let item = model.item(metric) {
            HStack(spacing: model.display.itemHorizontalPadding) {
                if item.usesGPTLogo {
                    Image(nsImage: Brand.template("MenuBarTemplate", points: 13))
                        .accessibilityHidden(true)
                } else if let symbol = item.symbolName {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                if metric == .tps, model.display.tpsLayout == .stacked, model.display.showTPSLabel {
                    VStack(spacing: 0) {
                        Text("TPS").font(.system(size: 7, weight: weight, design: design))
                        Text(item.tpsValue ?? "—")
                    }
                } else {
                    Text(item.title)
                }
            }
            .font(.system(size: model.display.normalizedFontSize, weight: weight, design: design))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, model.display.itemStyle == .capsule ? model.display.itemHorizontalPadding : 0)
            .background {
                if model.display.itemStyle == .capsule { Capsule().fill(color.opacity(0.15)) }
            }
            .accessibilityLabel(item.accessibilityLabel)
            .help(item.accessibilityLabel)
        } else {
            Text(Self.title(metric))
        }
    }

    static func title(_ metric: MenuBarMetric) -> String {
        switch metric {
        case .fiveHour: "5-hour quota"
        case .weekly: "7-day quota"
        case .tps: "Last valid response speed"
        case .todayTokens: "Today's local tokens"
        default: metric.rawValue
        }
    }

    private var weight: Font.Weight {
        switch model.display.fontWeight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }

    private var design: Font.Design {
        switch model.display.fontDesign {
        case .system: .default
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
    }

    private var color: Color {
        switch model.display.colorStyle {
        case .adaptive, .monochrome: .primary
        case .blue: .blue
        case .teal: .teal
        case .purple: .purple
        }
    }
}
