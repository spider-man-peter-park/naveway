import SwiftUI

struct CaptureAnnotationView: View {
    let image: CGImage
    let onApply: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tool: AnnotationTool = .rectangle
    @ViewState private var ink: AnnotationInk? = .red
    @ViewState private var customInk = Color.red
    @ViewState private var weight: CGFloat = 1
    @ViewState private var label = ""
    @ViewState private var style = AnnotationStyle()
    @ViewState private var marks: [AnnotationMark] = []
    @ViewState private var undone: [AnnotationMark] = []
    @ViewState private var pending: AnnotationMark?
    @ViewState private var measurement: AnnotationMark?
    @ViewState private var exporting = false
    @ViewState private var message: String?

    private var pixels: CGSize { CGSize(width: image.width, height: image.height) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Tool", selection: $tool) {
                    ForEach(AnnotationTool.allCases) { tool in
                        Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                    }
                }
                .fixedSize()
                if tool != .measure && tool != .mosaic {
                    Picker("Color", selection: $ink) {
                        ForEach(AnnotationInk.allCases) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                        Text("Custom").tag(nil as AnnotationInk?)
                    }
                    .fixedSize()
                    if ink == nil {
                        ColorPicker("Custom color", selection: $customInk, supportsOpacity: false)
                            .labelsHidden().accessibilityLabel("Custom ink color")
                    }
                }
                if tool != .measure {
                    Picker("Size", selection: $weight) {
                        Text("Fine").tag(CGFloat(0.7))
                        Text("Medium").tag(CGFloat(1))
                        Text("Bold").tag(CGFloat(1.8))
                    }.fixedSize()
                }
            }
            AnnotationStyleControls(tool: tool, style: $style)
            if tool == .text {
                TextField("Text to place on the image", text: $label)
                    .textFieldStyle(.roundedBorder)
            }
            VStack {
                GeometryReader { geometry in
                    let scale = min(geometry.size.width / pixels.width, geometry.size.height / pixels.height)
                    let frame = CGSize(width: pixels.width * scale, height: pixels.height * scale)
                    ZStack {
                        Image(decorative: image, scale: 1).resizable()
                        Canvas { graphics, _ in
                            graphics.withCGContext { cg in
                                cg.scaleBy(x: scale, y: scale)
                                for mark in marks { AnnotationDrawing.draw(mark, in: cg, source: image) }
                                if let mark = pending ?? (tool == .measure ? measurement : nil) {
                                    AnnotationDrawing.draw(mark, in: cg, source: image)
                                }
                            }
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .contentShape(Rectangle())
                    .gesture(drawingGesture(size: frame))
                    .accessibilityLabel("Screenshot annotation canvas")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(.quaternary)
            if let message { Text(message).foregroundStyle(.secondary) }
            if tool == .measure, let mark = pending ?? measurement {
                let box = mark.bounds(in: pixels)
                let w = Int(box.width.rounded()), h = Int(box.height.rounded())
                let length = Int(hypot(box.width, box.height).rounded())
                Text("\(w) × \(h) px   ·   \(length) px diagonal   ·   \(w * h) px²")
                    .monospacedDigit().textSelection(.enabled)
            } else if tool == .text || tool == .step {
                Text("Click the image to place \(tool == .text ? "text" : "a numbered step").")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Undo") { if let mark = marks.popLast() { undone.append(mark) } }
                    .keyboardShortcut("z", modifiers: .command).disabled(marks.isEmpty)
                Button("Redo") { if let mark = undone.popLast() { marks.append(mark) } }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(undone.isEmpty)
                Spacer()
                if exporting { ProgressView().controlSize(.small).accessibilityLabel("Saving annotations") }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction).disabled(marks.isEmpty)
            }
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 390)
        .disabled(exporting)
        .interactiveDismissDisabled(exporting)
    }

    private func normalized(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x / max(1, size.width))),
                y: min(1, max(0, point.y / max(1, size.height))))
    }

    private func drawingGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = normalized(value.startLocation, size: size)
                let end = normalized(value.location, size: size)
                if pending == nil {
                    let text: String
                    if tool == .step { text = String(1 + marks.filter { $0.tool == .step }.count) }
                    else { text = String(label.prefix(256)) }
                    var appearance = style
                    if ink == nil, let rgb = NSColor(customInk).usingColorSpace(.sRGB) {
                        appearance.customInk = .init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
                    }
                    pending = AnnotationMark(tool: tool, start: start, end: end,
                                             label: text, ink: ink ?? .red, weight: weight, style: appearance)
                    message = nil
                }
                pending?.end = end
                if pending?.usesBrush == true, pending?.points.last != end { pending?.points.append(end) }
            }
            .onEnded { value in
                guard var mark = pending else { return }
                pending = nil
                mark.end = normalized(value.location, size: size)
                if mark.tool == .measure { measurement = mark; return }
                guard mark.isValid else {
                    if mark.tool == .text { message = "Enter some text before placing it." }
                    return
                }
                marks.append(mark)
                undone.removeAll()
            }
    }

    private func apply() {
        exporting = true
        let source = image, edits = marks
        Task {
            let encoded = await Task.detached(priority: .userInitiated) {
                guard let result = AnnotationDrawing.render(source, marks: edits) else { return nil as Data? }
                return NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
            }.value
            exporting = false
            if let encoded { onApply(encoded) }
            else { message = "Naveway could not export this image at its original size." }
        }
    }
}
