import SwiftUI

struct AnnotationStyleControls: View {
    let tool: AnnotationTool
    @Binding var style: AnnotationStyle

    @ViewBuilder var body: some View {
        switch tool {
        case .rectangle, .oval:
            HStack {
                Toggle("Fill", isOn: $style.filled)
                choices("Stroke", $style.stroke)
            }
        case .line, .pen: choices("Stroke", $style.stroke)
        case .arrow:
            HStack { choices("Head", $style.head); choices("Stroke", $style.stroke) }
        case .highlighter:
            HStack {
                choices("Area", $style.mask)
                Text("Brightness")
                Slider(value: $style.brightness, in: 0.3...1.7, step: 0.1)
                    .accessibilityLabel("Highlight brightness").frame(maxWidth: 140)
                Text(Double(style.brightness).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            }
        case .mosaic:
            HStack {
                choices("Area", $style.mask)
                choices("Effect", $style.mosaic)
                Picker("Grain", selection: $style.blockSize) {
                    Text("Auto").tag(CGFloat.zero)
                    ForEach([6, 12, 24, 48], id: \.self) { Text("\($0) px").tag(CGFloat($0)) }
                }.fixedSize()
            }
        case .step:
            HStack { choices("Marker", $style.badge); choices("Font", $style.typeface) }
        case .text:
            HStack {
                choices("Font", $style.typeface)
                Picker("Text Size", selection: $style.fontSize) {
                    Text("Auto").tag(CGFloat.zero)
                    ForEach([12,18,24,36,48,72], id: \.self) { Text("\($0) px").tag(CGFloat($0)) }
                }.fixedSize()
            }
        case .measure: EmptyView()
        }
    }

    private func choices<T>(_ label: String, _ value: Binding<T>) -> some View
    where T: RawRepresentable & CaseIterable & Hashable, T.RawValue == String {
        Picker(label, selection: value) {
            ForEach(Array(T.allCases), id: \.self) { option in
                Text(option.rawValue.capitalized).tag(option)
            }
        }.fixedSize()
    }
}
