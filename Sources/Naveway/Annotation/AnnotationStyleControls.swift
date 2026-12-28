import SwiftUI

struct AnnotationStyleControls: View {
    let tool: AnnotationTool
    @Binding var style: AnnotationStyle
    @Binding var nextNumber: String
    var label: String = ""

    @ViewBuilder var body: some View {
        switch tool {
        case .rectangle, .oval:
            HStack(spacing: 18) {
                Toggle("Fill", isOn: $style.filled)
                choices("Stroke", $style.stroke)
            }
            if tool == .rectangle { corners }
            if style.filled {
                HStack {
                    optionalColor("Fill Color", $style.fillInk, fallback: .yellow)
                    Text("Fill Opacity")
                    Slider(value: $style.fillOpacity, in: 0...1, step: 0.05)
                        .accessibilityLabel("Fill Opacity").frame(maxWidth: 140)
                    Text(Double(style.fillOpacity).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
            }
        case .pen: choices("Stroke", $style.stroke)
        case .line:
            choices("Stroke", $style.stroke)
            lineAngle
        case .arrow:
            HStack { choices("Head", $style.head); choices("Stroke", $style.stroke) }
            lineAngle
        case .highlighter:
            HStack {
                choices("Area", $style.mask)
                Text("Brightness")
                Slider(value: $style.brightness, in: 0.3...1.7, step: 0.1)
                    .accessibilityLabel("Highlight brightness").frame(maxWidth: 140)
                Text(Double(style.brightness).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            }
            if style.mask == .rectangle { corners }
        case .mosaic:
            HStack {
                choices("Area", $style.mask)
                choices("Effect", $style.mosaic)
                Picker("Grain", selection: $style.blockSize) {
                    Text("Auto").tag(CGFloat.zero)
                    ForEach([6, 12, 24, 48], id: \.self) { Text("\($0) px").tag(CGFloat($0)) }
                }.fixedSize()
            }
            if style.mask == .rectangle { corners }
        case .step:
            ViewThatFits(in: .horizontal) {
                HStack { choices("Marker", $style.badge); textStyle }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { choices("Marker", $style.badge); textStyle }
            }
            HStack {
                Text("Next Number")
                TextField("Next Number", text: $nextNumber)
                    .labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 82)
                optionalColor("Number Color", $style.numberInk, fallback: .white)
            }
        case .text:
            HStack {
                textStyle
                Toggle("Leader Arrow", isOn: $style.textLeader)
            }.fixedSize()
            HStack {
                optionalColor("Text Background", $style.textBackground, fallback: .yellow)
                optionalColor("Text Outline", $style.textOutline, fallback: .black)
            }
        case .measure:
            VStack(alignment: .leading, spacing: 6) {
                if style.measurement == .inspect {
                    measurementPicker
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack { measurementPicker; textStyle }.fixedSize()
                        VStack(alignment: .leading, spacing: 6) { measurementPicker; textStyle }
                    }
                }
                if style.measurement == .automatic {
                    Stepper(value: $style.edgeTolerance, in: 0...255) {
                        HStack {
                            Text("Edge tolerance")
                            Text(style.edgeTolerance, format: .number).monospacedDigit()
                        }
                    }.fixedSize()
                }
            }
        }
    }

    private var measurementPicker: some View {
        Picker("Measurement", selection: $style.measurement) {
            ForEach(AnnotationMeasurement.Mode.allCases) { mode in
                Text(LocalizedStringKey(mode.rawValue)).tag(mode)
            }
        }.fixedSize()
    }

    private var corners: some View {
        let radius = Binding<CGFloat> {
            style.cornerRadii[tool] ?? 0
        } set: { value in
            style.cornerRadii[tool] = value.rounded()
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Corner radius")
                Slider(value: radius, in: 0...256)
                    .frame(maxWidth: 180).accessibilityLabel("Corner radius")
                Stepper(value: radius, in: 0...256, step: 1) {
                    Text("\(Int(radius.wrappedValue)) px").monospacedDigit().frame(minWidth: 52)
                }.fixedSize().accessibilityLabel("Corner radius")
                if radius.wrappedValue > 0 {
                    Button("Use square corners") { radius.wrappedValue = 0 }
                }
            }
            if tool == .mosaic && radius.wrappedValue > 0 {
                Label("Rounded corners leave part of the image visible.", systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var lineAngle: some View {
        HStack {
            Picker("Angle", selection: $style.angle) {
                Text("Free angle").tag(AnnotationStyle.Angle.free)
                ForEach([15, 30, 45, 90], id: \.self) {
                    Text("Every \($0)°").tag(AnnotationStyle.Angle.increment($0))
                }
                Text("Fixed angle").tag(AnnotationStyle.Angle.fixed)
            }.fixedSize()
            if style.angle == .fixed {
                Slider(value: Binding(get: { Double(style.fixedDegrees) },
                                      set: { style.fixedDegrees = Int($0.rounded()) }), in: 0...359)
                    .frame(maxWidth: 180).accessibilityLabel("Fixed angle")
                Stepper(value: $style.fixedDegrees, in: 0...359) {
                    Text(verbatim: "\(style.fixedDegrees)°").monospacedDigit().frame(minWidth: 42)
                }.fixedSize().accessibilityLabel("Fixed angle")
            }
        }
    }

    private func optionalColor(_ title: LocalizedStringKey, _ rgb: Binding<AnnotationStyle.RGB?>,
                               fallback: AnnotationInk) -> some View {
        let fallbackColor = Color(cgColor: fallback.color)
        let color = Binding<Color> {
            rgb.wrappedValue.map { Color(cgColor: $0.color) } ?? fallbackColor
        } set: { value in
            guard let converted = NSColor(value).usingColorSpace(.sRGB) else { return }
            rgb.wrappedValue = .init(red: converted.redComponent, green: converted.greenComponent,
                                     blue: converted.blueComponent)
        }
        return HStack(spacing: 4) {
            Toggle(title, isOn: Binding {
                rgb.wrappedValue != nil
            } set: { enabled in
                if enabled { color.wrappedValue = fallbackColor }
                else { rgb.wrappedValue = nil }
            })
            if rgb.wrappedValue != nil {
                ColorPicker(title, selection: color, supportsOpacity: false)
                    .labelsHidden().accessibilityLabel(title)
            }
        }
    }

    private var fontSample: String {
        switch tool {
        case .step: nextNumber
        case .measure: "640 × 480 px"
        default: label
        }
    }

    private var textStyle: some View {
        HStack {
            AnnotationFontPicker(typeface: $style.typeface, sample: fontSample)
            Picker("Text Size", selection: $style.fontSize) {
                Text("Auto").tag(CGFloat.zero)
                ForEach(AnnotationSizeTarget.fontSizes, id: \.self) { Text("\(Int($0)) px").tag($0) }
            }.fixedSize()
        }
    }

    private func choices<T>(_ label: LocalizedStringKey, _ value: Binding<T>) -> some View
    where T: RawRepresentable & CaseIterable & Hashable, T.RawValue == String {
        Picker(label, selection: value) {
            ForEach(Array(T.allCases), id: \.self) { option in
                Text(LocalizedStringKey(option.rawValue.capitalized)).tag(option)
            }
        }.fixedSize()
    }
}
