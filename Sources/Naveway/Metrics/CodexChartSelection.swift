import Charts
import SwiftUI

/// Both charts store stable IDs. Ordinal positions can change at every refresh.
struct CodexChartSelection {
    let ids: [String]
    let selection: Binding<String?>
    var isIndexing = false
    var preview: Binding<String?> = .constant(nil)

    // A partial scan cannot tell us that an inspected response has expired.
    var settledIDs: [String]? { isIndexing ? nil : ids }
    var pendingID: String? { isIndexing && current == nil ? selection.wrappedValue : nil }

    var current: String? {
        guard let id = selection.wrappedValue ?? preview.wrappedValue, ids.contains(id) else { return nil }
        return id
    }

    var picker: Binding<String?> {
        Binding(get: { current ?? pendingID }, set: { proposed in
            preview.wrappedValue = nil
            selection.wrappedValue = proposed.flatMap { ids.contains($0) || $0 == pendingID ? $0 : nil }
        })
    }

    // Both plots have one equal-width column per ID, including days without a reading.
    func inspect(x: CGFloat, width: CGFloat, hovering: Bool) {
        guard width.isFinite, width > 0, x.isFinite, !ids.isEmpty else { return }
        let fraction = min(1, max(0, x / width))
        let position = 0.5 + Double(fraction) * Double(ids.count)
        if hovering {
            guard selection.wrappedValue == nil else { return }
            let id = id(at: position)
            if preview.wrappedValue != id { preview.wrappedValue = id }
        } else {
            if selection.wrappedValue != id(at: position) { ordinal.wrappedValue = position }
        }
    }

    private func id(at ordinal: Double?) -> String? {
        guard let ordinal, ordinal.isFinite, !ids.isEmpty else { return nil }
        let position = min(Double(ids.count), max(1, ordinal.rounded()))
        return ids[Int(position) - 1]
    }

    var ordinal: Binding<Double?> {
        Binding(get: {
            current.flatMap { ids.firstIndex(of: $0) }.map { Double($0 + 1) }
        }, set: { value in
            picker.wrappedValue = id(at: value)
        })
    }

    func reconcile() {
        if let id = preview.wrappedValue, !ids.contains(id) { preview.wrappedValue = nil }
        if !isIndexing && selection.wrappedValue != nil && current == nil { picker.wrappedValue = nil }
    }

    func step(forward: Bool) {
        guard let id = current, let index = ids.firstIndex(of: id) else {
            picker.wrappedValue = forward ? ids.first : ids.last
            return
        }
        let next = index + (forward ? 1 : -1)
        picker.wrappedValue = ids.indices.contains(next) ? ids[next] : id
    }
}

extension View {
    func inspectableCodexChart(_ cursor: CodexChartSelection, value: Text) -> some View {
        modifier(CodexChartInput(cursor: cursor, value: value))
    }
}

private struct CodexChartInput: ViewModifier {
    let cursor: CodexChartSelection
    let value: Text
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let plot = geometry[anchor]
                        ChartPointerArea { x in
                            if !focused { focused = true }
                            cursor.inspect(x: x, width: plot.width, hovering: false)
                        }
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                cursor.inspect(x: point.x, width: plot.width, hovering: true)
                            case .ended:
                                cursor.preview.wrappedValue = nil
                            }
                        }
                        .frame(width: plot.width, height: plot.height)
                        .position(x: plot.midX, y: plot.midY)
                        .accessibilityHidden(true)
                    }
                }
            }
            .focusable()
            .focused($focused)
            .onKeyPress(.leftArrow) { cursor.step(forward: false); return .handled }
            .onKeyPress(.rightArrow) { cursor.step(forward: true); return .handled }
            .help("Click or drag to select a value. Use the Left and Right Arrow keys to move between values.")
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: cursor.step(forward: true)
                case .decrement: cursor.step(forward: false)
                @unknown default: break
                }
            }
            .onDisappear { cursor.preview.wrappedValue = nil }
            .onChange(of: cursor.settledIDs, initial: true) { cursor.reconcile() }
    }
}

// A menu popover can receive its first click before SwiftUI has focused the chart.
// Handle that press and subsequent drags in the same plot-local coordinate space.
private struct ChartPointerArea: NSViewRepresentable {
    let select: (CGFloat) -> Void

    func makeNSView(context: Context) -> PlotView { PlotView() }

    func updateNSView(_ view: PlotView, context: Context) {
        view.select = select
    }

    final class PlotView: NSView {
        var select: ((CGFloat) -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            select?(convert(event.locationInWindow, from: nil).x)
        }

        override func mouseDragged(with event: NSEvent) {
            select?(convert(event.locationInWindow, from: nil).x)
        }
    }
}
