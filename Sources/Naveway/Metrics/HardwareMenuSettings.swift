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
            metricSettings("CPU", \.cpuDisplay)
            metricSettings("GPU", \.gpuDisplay)
            metricSettings("Memory", \.ramDisplay)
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
            Toggle("Capsule background", isOn: Binding(
                get: { model.menuAppearance.itemStyle == .capsule },
                set: { model.updateMenuAppearance(\.itemStyle, to: $0 ? .capsule : .plain) }
            ))
        }
    }

    private func metricSettings(_ name: String, _ configuration: WritableKeyPath<DisplayOptions, SystemMetricDisplayOptions>) -> some View {
        Group {
            Toggle("Show \(name) icon", isOn: setting(configuration.appending(path: \.showIcon)))
            Toggle("Show \(name) label", isOn: setting(configuration.appending(path: \.showLabel)))
            Picker("\(name) label position", selection: setting(configuration.appending(path: \.labelPosition))) {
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

    var body: some View {
        if let item = model.menuItem(readout) {
            let options = model.menuAppearance
            HStack(spacing: options.itemHorizontalPadding) {
                if let symbol = item.symbolName {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                if let upload = item.networkUploadValue, let download = item.networkDownloadValue {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("↑ " + upload)
                        Text("↓ " + download)
                    }
                    .font(.system(size: min(10, options.normalizedFontSize), weight: weight, design: design))
                } else if labelPosition == .above, let label = item.systemLabel, let value = item.systemValue {
                    VStack(spacing: 0) {
                        Text(label).font(.system(size: 7, weight: weight, design: design))
                        Text(value)
                    }
                } else {
                    Text(item.title)
                }
            }
            .font(.system(size: options.normalizedFontSize, weight: weight, design: design))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, options.itemStyle == .capsule ? options.itemHorizontalPadding : 0)
            .background {
                if options.itemStyle == .capsule { Capsule().fill(color.opacity(0.15)) }
            }
            .accessibilityLabel(item.accessibilityLabel)
            .help(item.accessibilityLabel)
        } else {
            Text(model.menuTitle(readout))
        }
    }

    private var labelPosition: MenuBarLabelPosition {
        switch readout {
        case .cpu: model.menuAppearance.cpuDisplay.labelPosition
        case .gpu: model.menuAppearance.gpuDisplay.labelPosition
        case .memory: model.menuAppearance.ramDisplay.labelPosition
        case .network: .leading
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

    private var color: Color {
        switch model.menuAppearance.colorStyle {
        case .adaptive, .monochrome: .primary
        case .blue: .blue
        case .teal: .teal
        case .purple: .purple
        }
    }
}
