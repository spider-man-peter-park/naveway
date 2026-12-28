import CodexMeterCore
import SwiftUI

struct MetricBackgroundPicker: View {
    @Binding var style: MenuBarItemStyle

    var body: some View {
        Picker("Capsule background", selection: $style) {
            Text("On open").tag(MenuBarItemStyle.activeCapsule)
            Text("Always").tag(MenuBarItemStyle.capsule)
            Text("None").tag(MenuBarItemStyle.plain)
        }
        .pickerStyle(.segmented)
        .help("macOS highlights open menu items. Always also shows a background when closed.")
    }
}

@MainActor
@Observable
final class MetricLabelSelection {
    var isSelected = false
}

struct MetricLabelAppearance {
    enum Tint: Equatable {
        case neutral, low, critical, blue, teal, purple

        func color(light: Bool) -> Color {
            switch self {
            case .neutral: light ? .white : .black
            case .critical: light ? Color(red: 1, green: 0.64, blue: 0.66) : Color(red: 0.71, green: 0.08, blue: 0.14)
            case .low: light ? Color(red: 1, green: 0.77, blue: 0.51) : Color(red: 0.60, green: 0.26, blue: 0.03)
            case .blue: light ? Color(red: 0.62, green: 0.81, blue: 1) : Color(red: 0.08, green: 0.31, blue: 0.68)
            case .teal: light ? Color(red: 0.51, green: 0.86, blue: 0.84) : Color(red: 0.03, green: 0.36, blue: 0.38)
            case .purple: light ? Color(red: 0.82, green: 0.71, blue: 1) : Color(red: 0.41, green: 0.22, blue: 0.66)
            }
        }
    }

    let tint: Tint
    let drawsCapsule: Bool
    let inset: CGFloat

    init(options: DisplayOptions, selected: Bool, remaining: Double?, isTPS: Bool) {
        // macOS supplies the selected background. Keep the same padding throughout a selection.
        drawsCapsule = !selected && options.itemStyle == .capsule
        inset = isTPS ? (options.spacing == .compact ? 2 : 4)
            : (options.itemStyle == .capsule ? options.itemHorizontalPadding : 0)
        if selected || options.colorStyle == .monochrome {
            tint = .neutral
        } else if let remaining, remaining.isFinite, (0...20).contains(remaining) {
            tint = remaining <= 10 ? .critical : .low
        } else {
            switch options.colorStyle {
            case .adaptive, .monochrome: tint = .neutral
            case .blue: tint = .blue
            case .teal: tint = .teal
            case .purple: tint = .purple
            }
        }
    }
}

struct MetricLabelSurface: ViewModifier {
    let options: DisplayOptions
    var remaining: Double? = nil
    var isTPS = false
    @Environment(MetricLabelSelection.self) private var selection: MetricLabelSelection?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let appearance = MetricLabelAppearance(options: options, selected: selection?.isSelected == true,
                                              remaining: remaining, isTPS: isTPS)
        let dark = scheme == .dark
        let plain: Color = appearance.tint == .neutral ? .primary : appearance.tint.color(light: dark)
        let lightCapsule = dark && appearance.tint == .neutral
        content
            .foregroundStyle(appearance.drawsCapsule ? (lightCapsule ? Color.black : .white) : plain)
            .frame(minHeight: 20)
            .padding(.horizontal, appearance.inset)
            .background {
                if appearance.drawsCapsule {
                    Capsule().fill(appearance.tint.color(light: lightCapsule))
                }
            }
    }
}
