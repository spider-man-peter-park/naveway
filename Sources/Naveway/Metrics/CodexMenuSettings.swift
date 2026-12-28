import CodexMeterCore
import SwiftUI

struct CodexMenuSettings: View {
    let model: CodexMetricsModel
    @ViewState private var cadence = false

    var body: some View {
        CodexMenuIndicators(model: model)
        Section {
            Toggle("Automatic Local Refresh", isOn: Binding(
                get: { model.automaticLocalRefresh }, set: model.setAutomaticLocalRefresh
            ))
            Toggle("Automatic Account Refresh", isOn: Binding(
                get: { model.automaticRefresh }, set: model.setAutomaticRefresh
            ))
            DisclosureGroup("Refresh intervals", isExpanded: $cadence) {
                Stepper("Local activity every \(model.refresh.logInterval.formatted()) seconds",
                        value: refresh(\.logSeconds), in: 1...30, step: 1)
                    .disabled(!model.automaticLocalRefresh)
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
            Text("Local refresh reads Codex Desktop sessions on this Mac for daily tokens and response speed. You can still refresh manually or open a usage menu while it is paused.")
            Text("Automatic account checks use the current Codex sign-in, including after wake or reconnection. This setting applies only to the active Codex home. Manual checks and separately enabled notifications remain available.")
        }
    }

    private func refresh<Value>(_ keyPath: WritableKeyPath<RefreshOptions, Value>) -> Binding<Value> {
        Binding(get: { model.refresh[keyPath: keyPath] }, set: { model.updateRefresh(keyPath, to: $0) })
    }
}

struct CodexMenuIndicators: View {
    let model: CodexMetricsModel
    @ViewState private var presentation = false

    var body: some View {
        Section("Codex Menu Bar") {
            ForEach(CodexMetricsModel.menuMetrics, id: \.self) { metric in
                if metric != .fiveHour || model.readings.fiveHourAvailable != false {
                    Toggle(isOn: Binding(
                        get: { model.menuInserted(metric) },
                        set: { model.setMenuInserted(metric, $0) }
                    )) {
                        if metric == .todayTokens {
                            Label(CodexMetricLabel.title(metric), systemImage: DetailSection.today.symbol)
                        } else {
                            Text(CodexMetricLabel.title(metric))
                        }
                    }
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
                    CodexQuotaLabelEditor(model: model)
                }
                CodexAppearancePreview(options: model.display, includesFiveHour: model.readings.fiveHourAvailable != false)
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
                MetricBackgroundPicker(style: display(\.itemStyle))
            }
        }
    }

    private func display<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>) -> Binding<Value> {
        Binding(get: { model.display[keyPath: keyPath] }, set: { model.updateDisplay(keyPath, to: $0) })
    }
}

struct CodexMetricLabel: View {
    let model: CodexMetricsModel
    let metric: MenuBarMetric
    var describe: (String) -> Void = { _ in }
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let item = model.item(metric, language: preferences.language.codexMeterLanguage)
        let title = item?.accessibilityLabel ?? preferences.text(Self.titleKey(metric))
        let paused = (metric == .tps || metric == .todayTokens) && !model.automaticLocalRefresh
        let description = paused ? title + " · " + preferences.text("Local refresh paused") : title
        label(item)
            .accessibilityLabel(Text(verbatim: description))
            .onChange(of: description, initial: true) { _, description in
                describe(description)
            }
    }

    @ViewBuilder private func label(_ item: MenuBarItem?) -> some View {
        if let item {
            CodexReadoutLabel(item: item, options: model.display, remaining: remaining)
        } else {
            Text(Self.title(metric))
        }
    }

    static func title(_ metric: MenuBarMetric) -> LocalizedStringKey { LocalizedStringKey(titleKey(metric)) }

    static func titleKey(_ metric: MenuBarMetric) -> String {
        switch metric {
        case .fiveHour: "5-hour quota"
        case .weekly: "7-day quota"
        case .tps: "Last valid response speed"
        case .todayTokens: "Today's local tokens"
        default: metric.rawValue
        }
    }

    private var remaining: Double? {
        switch metric {
        case .fiveHour: model.readings.displayQuota?.fiveHour?.remainingPercent
        case .weekly: model.readings.displayQuota?.weekly?.remainingPercent
        default: nil
        }
    }
}

struct CodexReadoutLabel: View {
    let item: MenuBarItem
    let options: DisplayOptions
    let remaining: Double?
    var provider: AssistantProvider?

    var body: some View {
        content
            .font(.system(size: options.normalizedFontSize, weight: weight, design: design))
            .monospacedDigit()
            .modifier(MetricLabelSurface(options: options, remaining: remaining, isTPS: item.metric == .tps))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
    }

    @ViewBuilder private var content: some View {
        if let provider {
            MenuBarReservedText(value: item.title, examples: MenuBarLabelCapacity.provider(provider),
                                symbol: item.symbolName ?? "chart.bar", symbolSpacing: options.itemHorizontalPadding,
                                symbolWidth: max(14, options.normalizedFontSize + 2))
        } else {
            codexContent
        }
    }

    private var codexContent: some View {
        let metric = item.metric
        return HStack(spacing: options.itemHorizontalPadding) {
            if item.usesGPTLogo {
                Image(nsImage: Brand.template("MenuBarTemplate", points: 13))
                    .renderingMode(.template)
                    .accessibilityHidden(true)
            } else if metric != .todayTokens, let symbol = item.symbolName {
                Image(systemName: symbol).accessibilityHidden(true)
            }
            if metric == .fiveHour || metric == .weekly {
                MenuBarQuotaText(item: item, options: options)
            } else {
                let examples = MenuBarLabelCapacity.codex(metric, options: options)
                if metric == .tps, options.tpsLayout == .stacked, options.showTPSLabel {
                    VStack(spacing: 0) {
                        Text("TPS").font(.system(size: 7, weight: weight, design: design)).frame(height: 8)
                        MenuBarReservedText(value: item.tpsValue ?? "—", examples: examples)
                            .frame(height: max(12, options.normalizedFontSize))
                    }
                } else if !examples.isEmpty {
                    MenuBarReservedText(value: item.title, examples: examples,
                                        symbol: metric == .todayTokens ? item.symbolName : nil,
                                        symbolSpacing: options.itemHorizontalPadding)
                } else {
                    Text(verbatim: item.title)
                }
            }
        }
    }

    private var weight: Font.Weight {
        switch options.fontWeight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }

    private var design: Font.Design {
        switch options.fontDesign {
        case .system: .default
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
    }
}
