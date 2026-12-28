import SwiftUI

enum AnnotationSizeTarget {
    case stroke, text

    static let weights: [CGFloat] = [0.4, 0.7, 1, 1.4, 1.8, 2.5, 3.5, 5]
    static let fontSizes: [CGFloat] = [8, 10, 12, 14, 16, 18, 20, 24, 28, 32, 36, 42, 48, 60, 72, 96, 128, 192, 256]

    init?(tool: AnnotationTool, style: AnnotationStyle) {
        switch tool {
        case .rectangle, .oval, .line, .arrow, .pen: self = .stroke
        case .highlighter, .mosaic:
            guard style.mask == .brush else { return nil }
            self = .stroke
        case .text, .step: self = .text
        case .measure:
            guard style.measurement != .inspect else { return nil }
            self = .text
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .stroke: "Scroll over the image to change the stroke width."
        case .text: "Scroll over the image to change the text size."
        }
    }

    func adjust(by steps: Int, tool: AnnotationTool, pixels: CGSize, weight: inout CGFloat,
                style: inout AnnotationStyle, pending: inout AnnotationMark?) {
        guard steps != 0, pending == nil || pending?.tool == tool else { return }
        let values = self == .stroke ? Self.weights : Self.fontSizes
        var value = weight
        if self == .text {
            let unit = AnnotationDrawing.strokeWidth(for: pixels, weight: weight)
            value = style.fontSize > 0 ? style.fontSize : AnnotationDrawing.automaticFontSize(for: tool, unit: unit)
        }
        let next: CGFloat
        if steps > 0 {
            guard let index = values.firstIndex(where: { $0 > value }) else { return }
            next = values[min(values.count - 1, index + min(steps, values.count) - 1)]
        } else {
            guard let index = values.lastIndex(where: { $0 < value }) else { return }
            next = values[max(0, index + max(steps, -values.count) + 1)]
        }
        switch self {
        case .stroke:
            weight = next
            pending?.weight = next
        case .text:
            style.fontSize = next
            pending?.style.fontSize = next
        }
    }
}

struct AnnotationScrollSteps {
    private var remainder: CGFloat = 0
    private var lastTime: TimeInterval = 0

    mutating func take(x: CGFloat, y: CGFloat, precise: Bool, phase: NSEvent.Phase,
                       momentum: NSEvent.Phase, time: TimeInterval) -> Int {
        guard momentum.isEmpty, phase.isDisjoint(with: [.ended, .cancelled]),
              x.isFinite, y.isFinite, abs(y) > abs(x) else {
            remainder = 0
            return 0
        }
        if !precise {
            remainder = 0
            return y > 0 ? 1 : -1
        }
        if phase.contains(.began) || time - lastTime > 0.4 || remainder.sign != y.sign { remainder = 0 }
        lastTime = time
        // Trackpad deltas arrive in points. Do not advance a preset for every pixel of motion.
        remainder += min(54, max(-54, y))
        let steps = Int(remainder / 18)
        remainder -= CGFloat(steps * 18)
        return steps
    }
}

struct AnnotationScrollControl: NSViewRepresentable {
    let tool: AnnotationTool
    let target: AnnotationSizeTarget?
    let adjust: (Int) -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }

    func updateNSView(_ view: Monitor, context: Context) {
        view.configure(tool: tool, target: context.environment.isEnabled ? target : nil, adjust: adjust)
    }

    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

    final class Monitor: NSView {
        private var monitor: Any?
        private var steps = AnnotationScrollSteps()
        private var tool: AnnotationTool?
        private var target: AnnotationSizeTarget?
        private var adjust: ((Int) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(tool: AnnotationTool, target: AnnotationSizeTarget?, adjust: @escaping (Int) -> Void) {
            if self.tool != tool || self.target != target { steps = AnnotationScrollSteps() }
            self.tool = tool
            self.target = target
            self.adjust = adjust
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
        }

        func handle(_ event: NSEvent) -> Bool {
            guard event.type == .scrollWheel, let window, window.isKeyWindow, event.window === window,
                  window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor, target != nil, let adjust,
                  event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty,
                  bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)) else {
                steps = AnnotationScrollSteps()
                return false
            }
            let count = steps.take(x: event.scrollingDeltaX, y: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                   phase: event.phase, momentum: event.momentumPhase, time: event.timestamp)
            guard count != 0 else { return false }
            adjust(count)
            return true
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            steps = AnnotationScrollSteps()
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
