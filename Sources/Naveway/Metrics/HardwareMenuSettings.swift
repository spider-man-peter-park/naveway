import CodexMeterCore
import SwiftUI

struct HardwareMenuSettings: View {
    let model: MonitorModel
    @ViewState private var expanded = false

    var body: some View {
        DisclosureGroup("System menu appearance", isExpanded: $expanded) {
            Menu("Apply Preset") {
                Button("Minimal") { model.applyMenuPreset(.minimal) }
                Button("Balanced") { model.applyMenuPreset(.balanced) }
                Button("Elegant") { model.applyMenuPreset(.elegant) }
            }
            metricSettings("CPU", setting(\.cpuDisplay))
            metricSettings("GPU", setting(\.gpuDisplay))
            metricSettings("Memory", setting(\.ramDisplay))
            metricSettings("Startup Disk", Binding(get: { model.diskMenuAppearance }, set: model.updateDiskMenuAppearance))
            Toggle("Show network upload", isOn: setting(\.showNetworkUpload))
            Toggle("Show network download", isOn: setting(\.showNetworkDownload))
            Stepper("Font size \(Int(model.menuAppearance.normalizedFontSize)) pt",
                    value: setting(\.fontSize), in: 9...16, step: 1)
            Picker("Font design", selection: setting(\.fontDesign)) {
                Text("System").tag(MenuBarFontDesign.system)
                Text("Rounded").tag(MenuBarFontDesign.rounded)
                Text("Monospaced").tag(MenuBarFontDesign.monospaced)
            }
            Picker("Weight", selection: setting(\.fontWeight)) {
                Text("Regular").tag(MenuBarFontWeight.regular)
                Text("Medium").tag(MenuBarFontWeight.medium)
                Text("Semibold").tag(MenuBarFontWeight.semibold)
            }
            Picker("Color", selection: setting(\.colorStyle)) {
                Text("Adaptive").tag(MenuBarColorStyle.adaptive)
                Text("Monochrome").tag(MenuBarColorStyle.monochrome)
                Text("Blue").tag(MenuBarColorStyle.blue)
                Text("Teal").tag(MenuBarColorStyle.teal)
                Text("Purple").tag(MenuBarColorStyle.purple)
            }
            Picker("Spacing", selection: setting(\.spacing)) {
                Text("Compact").tag(MenuBarSpacing.compact)
                Text("Comfortable").tag(MenuBarSpacing.comfortable)
            }
            MetricBackgroundPicker(style: setting(\.itemStyle))
        }
    }

    private func metricSettings(_ name: LocalizedStringKey, _ configuration: Binding<SystemMetricDisplayOptions>) -> some View {
        Group {
            Toggle("Show \(Text(name)) icon", isOn: configuration.showIcon)
            Toggle("Show \(Text(name)) label", isOn: configuration.showLabel)
            Picker("\(Text(name)) label position", selection: configuration.labelPosition) {
                Text("Left").tag(MenuBarLabelPosition.leading)
                Text("Above").tag(MenuBarLabelPosition.above)
            }
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>) -> Binding<Value> {
        Binding(get: { model.menuAppearance[keyPath: keyPath] }, set: { model.updateMenuAppearance(keyPath, to: $0) })
    }
}

struct HardwareMetricLabel: View {
    let model: MonitorModel
    let readout: MonitorReadout
    var describe: (String) -> Void = { _ in }
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let item = item
        label(item)
            .onChange(of: item?.accessibilityLabel ?? model.menuTitle(readout), initial: true) { _, description in
                describe(description)
            }
    }

    @ViewBuilder private func label(_ item: ReadoutValue?) -> some View {
        if let item {
            let options = model.menuAppearance
            HStack(spacing: options.itemHorizontalPadding) {
                if let upload = item.networkUploadValue, let download = item.networkDownloadValue {
                    VStack(alignment: .trailing, spacing: 0) {
                        rate(upload, prefix: "↑ ").frame(height: 10)
                        rate(download, prefix: "↓ ").frame(height: 10)
                    }
                    .font(.system(size: min(10, max(8, options.normalizedFontSize - 2)), weight: weight, design: design))
                } else if let upload = item.networkUploadValue {
                    rate(upload, prefix: "↑ ")
                } else if let download = item.networkDownloadValue {
                    rate(download, prefix: "↓ ")
                } else if labelPosition == .above, let label = item.systemLabel, let value = item.systemValue {
                    VStack(spacing: 0) {
                        HStack(spacing: 2) {
                            if let symbol = item.symbolName { Image(systemName: symbol).accessibilityHidden(true) }
                            Text(verbatim: label)
                        }
                        .font(.system(size: 7, weight: weight, design: design))
                        .frame(height: 8)
                        MenuBarReservedText(value: value, examples: systemExamples)
                            .frame(height: max(12, options.normalizedFontSize))
                    }
                } else {
                    let prefix = item.systemLabel.map { $0 + " " } ?? ""
                    MenuBarReservedText(value: item.title, examples: systemExamples.map { prefix + $0 },
                                        symbol: item.symbolName, symbolSpacing: options.itemHorizontalPadding)
                }
            }
            .font(.system(size: options.normalizedFontSize, weight: weight, design: design))
            .monospacedDigit()
            .modifier(MetricLabelSurface(options: options))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
        } else if model.paused {
            Text("\(Text(LocalizedStringKey(readout.rawValue))) paused")
        } else {
            Text(model.menuTitle(readout))
        }
    }

    private var systemExamples: [String] {
        readout == .disk ? MenuBarLabelCapacity.disk : MenuBarLabelCapacity.percent
    }

    private func rate(_ value: String, prefix: String) -> some View {
        MenuBarReservedText(value: prefix + value, examples: MenuBarLabelCapacity.rates.map { prefix + $0 })
    }

    private var item: ReadoutValue? {
        guard !model.paused else { return nil }
        guard readout == .disk else {
            return model.menuItem(readout, language: preferences.language.codexMeterLanguage)
                .map { ReadoutValue(title: $0.title, accessibilityLabel: $0.accessibilityLabel, symbolName: $0.symbolName,
                                    systemLabel: $0.systemLabel, systemValue: $0.systemValue,
                                    networkUploadValue: $0.networkUploadValue, networkDownloadValue: $0.networkDownloadValue) }
        }
        let appearance = model.diskMenuAppearance
        let label = appearance.showLabel ? preferences.text("Disk") : nil
        let value = SystemMetricsFormatter.bytes(model.currentDiskSpace?.availableBytes)
        return ReadoutValue(title: label.map { "\($0) \(value)" } ?? value,
                            accessibilityLabel: String(format: preferences.text("Available startup disk space: %@"),
                                                       locale: preferences.locale, value),
                            symbolName: appearance.showIcon ? "internaldrive" : nil,
                            systemLabel: label, systemValue: value)
    }

    private struct ReadoutValue {
        let title: String
        let accessibilityLabel: String
        var symbolName: String?
        var systemLabel: String?
        var systemValue: String?
        var networkUploadValue: String?
        var networkDownloadValue: String?
    }

    private var labelPosition: MenuBarLabelPosition {
        switch readout {
        case .cpu: model.menuAppearance.cpuDisplay.labelPosition
        case .gpu: model.menuAppearance.gpuDisplay.labelPosition
        case .memory: model.menuAppearance.ramDisplay.labelPosition
        case .network: .leading
        case .disk: model.diskMenuAppearance.labelPosition
        }
    }

    private var weight: Font.Weight {
        switch model.menuAppearance.fontWeight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
    }

    private var design: Font.Design {
        switch model.menuAppearance.fontDesign {
        case .system: .default
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
    }

}
