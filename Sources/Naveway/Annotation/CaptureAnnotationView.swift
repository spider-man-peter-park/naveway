import SwiftUI

struct AnnotationEdits {
    private(set) var marks: [AnnotationMark] = []
    private(set) var undone: [AnnotationMark] = []
    var nextNumber = "1"
    var pending: AnnotationMark?
    private(set) var isDrawing = false

    var canApply: Bool { !isDrawing && !marks.isEmpty }

    mutating func beginDrawing(_ mark: AnnotationMark) {
        guard !isDrawing else { return }
        isDrawing = true
        pending = mark
    }

    mutating func cancelDrawing() {
        // Keep the gesture active so continued motion cannot recreate a discarded stroke.
        pending = nil
    }

    @discardableResult
    mutating func endDrawing() -> AnnotationMark? {
        defer {
            isDrawing = false
            pending = nil
        }
        return pending
    }

    var stepLabel: String? {
        let digits = nextNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: nil)
        guard digits.utf8.count <= String(Int.max).utf8.count,
              digits.utf8.allSatisfy({ (48...57).contains($0) }), Int(digits) != nil else { return nil }
        return digits
    }

    mutating func append(_ mark: AnnotationMark) {
        guard !isDrawing, mark.isValid, mark.tool != .step || !mark.label.isEmpty else { return }
        commit(mark)
        undone.removeAll()
    }

    mutating func undo() {
        guard !isDrawing, let mark = marks.popLast() else { return }
        if mark.tool == .step { nextNumber = mark.label }
        undone.append(mark)
    }

    mutating func redo() {
        if !isDrawing, let mark = undone.popLast() { commit(mark) }
    }

    private mutating func commit(_ mark: AnnotationMark) {
        marks.append(mark)
        guard mark.tool == .step, let number = Int(mark.label) else { return }
        guard number < Int.max else { nextNumber = ""; return }
        let next = String(number + 1)
        nextNumber = String(repeating: "0", count: max(0, mark.label.count - next.count)) + next
    }
}

struct CaptureAnnotationView: View {
    let image: CGImage
    let imageDPI: Double?
    let onApply: (Data) -> Void
    let onOutput: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptureToolbarLayout.key) private var toolbarData = Data()
    @ViewState private var editingToolbar = false
    @ViewState private var tool: AnnotationTool = .rectangle
    @ViewState private var ink: AnnotationInk? = .red
    @ViewState private var customInk = Color.red
    @ViewState private var weight: CGFloat = 1
    @ViewState private var label = ""
    @ViewState private var style = AnnotationStyle()
    @ViewState private var edits = AnnotationEdits()
    @GestureState private var dragging = false
    @ViewState private var inspection: AnnotationMark?
    @ViewState private var exporting = false
    @ViewState private var message: CaptureMessage?

    private var pixels: CGSize { CGSize(width: image.width, height: image.height) }
    private var inspecting: Bool { tool == .measure && style.measurement == .inspect }
    private var sizeTarget: AnnotationSizeTarget? { AnnotationSizeTarget(tool: tool, style: style) }

    init(image: CGImage, imageDPI: Double? = nil, onOutput: @escaping (Data) -> Void = { _ in },
         onApply: @escaping (Data) -> Void) {
        self.image = image
        self.imageDPI = imageDPI
        self.onApply = onApply
        self.onOutput = onOutput
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                AnnotationToolStrip(order: CaptureToolbarLayout(data: toolbarData).tools, tool: $tool) {
                    editingToolbar = true
                }
                if !inspecting && tool != .mosaic {
                    Picker(LocalizedStringKey(tool == .step ? "Marker Color" : "Color"), selection: $ink) {
                        ForEach(AnnotationInk.allCases) { Text(LocalizedStringKey($0.rawValue.capitalized)).tag(Optional($0)) }
                        Text("Custom").tag(nil as AnnotationInk?)
                    }
                    .fixedSize()
                    if ink == nil {
                        ColorPicker("Custom color", selection: $customInk, supportsOpacity: false)
                            .labelsHidden().accessibilityLabel("Custom ink color")
                    }
                }
                if !inspecting {
                    Picker("Size", selection: $weight) {
                        ForEach(AnnotationSizeTarget.weights, id: \.self) { value in
                            switch value {
                            case 0.7: Text("Fine (70%)").tag(value)
                            case 1: Text("Medium (100%)").tag(value)
                            case 1.8: Text("Bold (180%)").tag(value)
                            default: Text(Double(value), format: .percent).tag(value)
                            }
                        }
                    }.fixedSize()
                }
            }
            AnnotationStyleControls(tool: tool, style: $style, nextNumber: $edits.nextNumber, label: label)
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
                                for mark in edits.marks { AnnotationDrawing.draw(mark, in: cg, source: image) }
                                if let mark = edits.pending ?? (inspecting ? inspection : nil) {
                                    AnnotationDrawing.draw(mark, in: cg, source: image)
                                }
                            }
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .background {
                        AnnotationScrollControl(tool: tool, target: sizeTarget) { steps in
                            guard !exporting, !editingToolbar, !edits.isDrawing || edits.pending != nil,
                                  tool != .step || edits.stepLabel != nil else { return }
                            sizeTarget?.adjust(by: steps, tool: tool, pixels: pixels, weight: &weight,
                                               style: &style, pending: &edits.pending)
                        }
                        .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .gesture(drawingGesture(size: frame))
                    .allowsHitTesting(tool != .step || edits.stepLabel != nil)
                    .accessibilityLabel("Screenshot annotation canvas")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(.quaternary)
            if let message { CaptureMessageView(message: message) }
            if tool == .step, edits.stepLabel == nil {
                Text("Enter a whole number of 0 or greater.").foregroundStyle(.red)
            } else if inspecting, let mark = edits.pending ?? inspection {
                let box = mark.bounds(in: pixels)
                let w = Int(box.width.rounded()), h = Int(box.height.rounded())
                let length = Int(hypot(box.width, box.height).rounded())
                Text("\(w) × \(h) px   ·   \(length) px diagonal   ·   \(w * h) px²")
                    .monospacedDigit().textSelection(.enabled)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { drawingHints }
                    VStack(alignment: .leading, spacing: 3) { drawingHints }
                }.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Undo") { edits.undo() }
                    .background(NavewayButtonShortcut(key: .undoAnnotation) { edits.undo() })
                    .help(Text(verbatim: "⌘Z"))
                    .disabled(edits.isDrawing || edits.marks.isEmpty)
                Button("Redo") { edits.redo() }
                    .background(NavewayButtonShortcut(key: .redoAnnotation) { edits.redo() })
                    .help(Text(verbatim: "⇧⌘Z"))
                    .disabled(edits.isDrawing || edits.undone.isEmpty)
                CaptureExportButton(screenshot: screenshot, onOutput: onOutput) { message = $0 }
                    .disabled(edits.isDrawing)
                Spacer()
                if exporting { ProgressView().controlSize(.small).accessibilityLabel("Saving annotations") }
                Button("Cancel") {
                    if edits.isDrawing { edits.cancelDrawing() }
                    else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction).disabled(!edits.canApply)
            }
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 390)
        .disabled(exporting)
        .interactiveDismissDisabled(exporting || edits.isDrawing)
        .onChange(of: toolbarData, initial: true) { previous, updated in
            let order = CaptureToolbarLayout(data: updated).tools
            tool = AnnotationToolRow.firstTool(in: order, keeping: previous == updated ? nil : tool)
        }
        .onChange(of: tool) { edits.cancelDrawing() }
        .onChange(of: dragging) {
            // SwiftUI resets gesture state even when an interruption skips onEnded.
            if !dragging && edits.isDrawing { edits.endDrawing() }
        }
        .navewaySheet(isPresented: $editingToolbar) { CaptureToolbarSettings() }
        .navewayLocale()
    }

    @ViewBuilder private var drawingHints: some View {
        if let gestureHint { Text(gestureHint) }
        if let sizeTarget { Text(sizeTarget.hint) }
    }

    private var gestureHint: LocalizedStringKey? {
        switch tool {
        case .line, .arrow:
            switch style.angle {
            case .free: "Hold Shift while drawing to snap to 45° increments."
            case .fixed: "Angles start to the right and increase clockwise."
            case .increment: nil
            }
        case .text: style.textLeader ? "Drag from the target to the text label." : "Click the image to place text."
        case .step: "Click the image to place a numbered step."
        case .measure where style.measurement == .automatic: "Click for color spans or drag around an element to measure its outer edges."
        case .measure where style.measurement == .color: "Click a pixel to label its color."
        case .measure where !inspecting: "Drag to place a measurement."
        default: nil
        }
    }

    private func normalized(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x / max(1, size.width))),
                y: min(1, max(0, point.y / max(1, size.height))))
    }

    private func endpoint(_ point: CGPoint, for mark: AnnotationMark) -> CGPoint {
        mark.endpoint(for: point, in: pixels, holdingShift: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
    }

    private func drawingGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                let start = normalized(value.startLocation, size: size)
                let end = normalized(value.location, size: size)
                if !edits.isDrawing {
                    let mark = draft(from: start, to: end)
                    edits.beginDrawing(mark)
                    message = nil
                }
                if let mark = edits.pending { edits.pending?.end = endpoint(end, for: mark) }
                if edits.pending?.usesBrush == true, edits.pending?.points.last != end { edits.pending?.points.append(end) }
                if let mark = edits.pending, mark.tool == .measure {
                    let box = mark.bounds(in: pixels)
                    let deferDetection = mark.style.measurement == .automatic && !ElementMeasurement.canPreview(box)
                    edits.pending?.measurement = deferDetection ? nil : AnnotationMeasurement.resolve(mark, source: image)
                }
            }
            .onEnded { value in
                guard var mark = edits.endDrawing() else { return }
                let end = endpoint(normalized(value.location, size: size), for: mark)
                if end != mark.end || (mark.tool == .measure && mark.measurement == nil) {
                    mark.end = end
                    if mark.tool == .measure { mark.measurement = AnnotationMeasurement.resolve(mark, source: image) }
                }
                if mark.tool == .measure, mark.style.measurement == .inspect {
                    inspection = mark
                    return
                }
                guard mark.isValid else {
                    if mark.tool == .text, mark.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        message = "Enter some text before placing it."
                    }
                    if mark.tool == .measure, mark.style.measurement == .color { message = "Select a visible pixel." }
                    return
                }
                edits.append(mark)
            }
    }

    private func draft(from start: CGPoint, to end: CGPoint) -> AnnotationMark {
        let text = tool == .step ? edits.stepLabel ?? "" : String(label.prefix(256))
        var appearance = style
        if ink == nil, let rgb = NSColor(customInk).usingColorSpace(.sRGB) {
            appearance.customInk = .init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
        }
        return AnnotationMark(tool: tool, start: start, end: end, label: text, ink: ink ?? .red, weight: weight, style: appearance)
    }

    private func apply() {
        guard edits.canApply, !exporting else { return }
        exporting = true
        let snapshot = screenshot
        Task {
            let encoded = try? await snapshot.renderPNG()
            exporting = false
            if let encoded { onApply(encoded) }
            else { message = "Naveway could not export this image at its original size." }
        }
    }

    private var screenshot: ShareableScreenshot {
        .annotated(image, dpi: imageDPI, marks: edits.marks)
    }
}
