import AppKit
import Testing
@testable import Naveway

struct AnnotationScrollTests {
    private final class KeyPanel: NSPanel {
        override var isKeyWindow: Bool { true }
    }

    private final class WheelEvent: NSEvent {
        var destination: NSWindow?
        var point = CGPoint.zero
        var keys: NSEvent.ModifierFlags = []
        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { destination }
        override var locationInWindow: NSPoint { point }
        override var scrollingDeltaX: CGFloat { 0 }
        override var scrollingDeltaY: CGFloat { 1 }
        override var modifierFlags: NSEvent.ModifierFlags { keys }
        override var hasPreciseScrollingDeltas: Bool { false }
        override var phase: NSEvent.Phase { [] }
        override var momentumPhase: NSEvent.Phase { [] }
        override var timestamp: TimeInterval { 1 }
    }

    @Test @MainActor func scrollingOnlyAdjustsTheVisibleImageInTheActiveEditor() throws {
        let panel = KeyPanel(contentRect: CGRect(x: 0, y: 0, width: 600, height: 440), styleMask: .borderless,
                             backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let monitor = AnnotationScrollControl.Monitor(frame: CGRect(x: 100, y: 60, width: 400, height: 320))
        monitor.clipsToBounds = false
        try #require(panel.contentView).addSubview(monitor)
        var steps = 0
        monitor.configure(tool: .rectangle, target: .stroke) { steps += $0 }
        let event = WheelEvent()
        event.point = CGPoint(x: 300, y: 220)
        #expect(!monitor.handle(event))
        event.destination = panel
        #expect(monitor.handle(event))
        for key: NSEvent.ModifierFlags in [.control, .shift, .command, .option] {
            event.keys = key
            #expect(!monitor.handle(event))
        }
        event.keys = []
        for point in [CGPoint(x: 99, y: 220), CGPoint(x: 501, y: 220), CGPoint(x: 300, y: 400)] {
            event.point = point
            #expect(!monitor.handle(event))
        }
        event.point = CGPoint(x: 300, y: 220)
        monitor.configure(tool: .measure, target: nil) { steps += $0 }
        #expect(!monitor.handle(event))
        monitor.removeFromSuperview()
        #expect(!monitor.handle(event))
        #expect(steps == 1)
    }

    @Test func trackpadAccumulatesVerticalMotionAndDiscardsInertiaAndStaleDeltas() {
        var input = AnnotationScrollSteps()
        func take(_ y: CGFloat, x: CGFloat = 0, phase: NSEvent.Phase = .changed,
                  momentum: NSEvent.Phase = [], time: TimeInterval = 1) -> Int {
            input.take(x: x, y: y, precise: true, phase: phase, momentum: momentum, time: time)
        }
        #expect(take(9, phase: .began) == 0)
        #expect(take(8) == 0)
        #expect(take(2) == 1)
        #expect(take(35) == 2)
        #expect(take(17) == 0)
        #expect(take(-2) == 0)
        #expect(take(-16) == -1)
        #expect(take(20, x: 30) == 0)
        #expect(take(40, momentum: .changed) == 0)
        #expect(take(15) == 0)
        #expect(take(5, time: 2) == 0)
        #expect(take(36, phase: .ended) == 0)
        #expect(take(16, phase: .began) == 0)
        #expect(take(2, phase: .cancelled) == 0)
        #expect(take(2) == 0)
        #expect(take(.nan) == 0)
        #expect(take(.infinity) == 0)
        #expect(take(5000) == 3)
    }

    @Test func mouseNotchesAndEligibleTools() {
        var input = AnnotationScrollSteps()
        for delta: CGFloat in [0.1, 1, -1, 50, -10] {
            #expect(input.take(x: 0, y: delta, precise: false, phase: [], momentum: [], time: 10) == (delta > 0 ? 1 : -1))
        }
        for tool in [AnnotationTool.line, .arrow, .rectangle, .oval, .pen] {
            #expect(AnnotationSizeTarget(tool: tool, style: .init()) == .stroke)
        }
        for tool in [AnnotationTool.text, .step] {
            #expect(AnnotationSizeTarget(tool: tool, style: .init()) == .text)
        }
        var style = AnnotationStyle()
        #expect(AnnotationSizeTarget(tool: .measure, style: style) == nil)
        style.measurement = .horizontal
        #expect(AnnotationSizeTarget(tool: .measure, style: style) == .text)
        for tool in [AnnotationTool.highlighter, .mosaic] {
            style.mask = .rectangle
            #expect(AnnotationSizeTarget(tool: tool, style: style) == nil)
            style.mask = .brush
            #expect(AnnotationSizeTarget(tool: tool, style: style) == .stroke)
        }
    }

    @Test func strokeChangesApplyToDraftOnlyAndTravelThroughUndoAndRedo() throws {
        var weight: CGFloat = 1
        var style = AnnotationStyle()
        style.fontSize = 32
        var draft: AnnotationMark? = AnnotationMark(tool: .arrow, start: .zero, end: CGPoint(x: 0.5, y: 0.5), style: style)
        var edits = AnnotationEdits()
        edits.append(try #require(draft))
        let pixels = CGSize(width: 1000, height: 800)
        func move(_ steps: Int) {
            AnnotationSizeTarget.stroke.adjust(by: steps, tool: .arrow, pixels: pixels, weight: &weight,
                                               style: &style, pending: &draft)
        }
        move(2)
        #expect(weight == 1.8 && draft?.weight == 1.8)
        #expect(style.fontSize == 32 && draft?.style.fontSize == 32)
        edits.append(try #require(draft))
        draft = nil
        edits.undo()
        move(Int.max)
        #expect(weight == AnnotationSizeTarget.weights.last)
        edits.redo()
        #expect(edits.marks.map(\.weight) == [1, 1.8])
        move(Int.min)
        #expect(weight == AnnotationSizeTarget.weights.first)
        move(-1)
        #expect(weight == AnnotationSizeTarget.weights.first)
    }

    @Test func automaticTextStartsAtTheRenderedPixelSizeAndNeverMovesInTheWrongDirection() {
        for tool in [AnnotationTool.text, .measure, .step] {
            for edge: CGFloat in [100, 960, 4096, 16000] {
                let pixels = CGSize(width: edge, height: edge)
                var weight: CGFloat = 1
                let unit = AnnotationDrawing.strokeWidth(for: pixels, weight: weight)
                let automatic = AnnotationDrawing.automaticFontSize(for: tool, unit: unit)
                for direction in [-1, 1] {
                    var style = AnnotationStyle()
                    var draft: AnnotationMark? = AnnotationMark(tool: tool, start: .zero, end: .zero, label: "Example")
                    AnnotationSizeTarget.text.adjust(by: direction, tool: tool, pixels: pixels, weight: &weight,
                                                     style: &style, pending: &draft)
                    let expected = direction > 0 ? AnnotationSizeTarget.fontSizes.first { $0 > automatic }
                                                 : AnnotationSizeTarget.fontSizes.last { $0 < automatic }
                    #expect(style.fontSize == (expected ?? 0))
                    #expect(weight == 1 && draft?.style.fontSize == style.fontSize)
                }
            }
        }
    }
}

struct PinThumbnailSizingTests {
    @Test func contentFitsEitherDisplayOrientationWithoutScalingTheTitleBar() {
        let minimum = CGSize(width: 140, height: 100)
        for (w, h, width, height) in [(1760, 920, 1080, 1890), (920, 1760, 1920, 1050),
                                      (480, 280, 1920, 1050), (600, 500, 600, 524)] {
            let requested = CGSize(width: w, height: h + 24)
            let area = CGSize(width: width, height: height)
            let result = PinThumbnailSizing.restoredSize(requested, content: CGSize(width: w, height: h),
                                                         minimum: minimum, available: area)
            let scale = min(1, CGFloat(width) / CGFloat(w), CGFloat(height - 24) / CGFloat(h))
            #expect(abs(result.width - CGFloat(w) * scale) <= 0.5)
            #expect(abs(result.height - 24 - CGFloat(h) * scale) <= 0.5)
            #expect(result.width <= area.width && result.height <= area.height)
        }
    }

    @Test func movingBackRestoresOriginalUnlessUserResizedThePanel() {
        var sizing = PinThumbnailSizing()
        let original = CGSize(width: 1760, height: 944)
        let adapted = CGSize(width: 1080, height: 589)
        let custom = CGSize(width: 640, height: 475)
        #expect(sizing.sizeBeforeCollapsing(original) == original)
        sizing.didRestore(requested: original, actual: adapted)
        #expect(sizing.sizeBeforeCollapsing(adapted) == original)
        sizing.didRestore(requested: original, actual: adapted)
        #expect(sizing.sizeBeforeCollapsing(custom) == custom)
        sizing.didRestore(requested: custom, actual: custom)
        #expect(sizing.sizeBeforeCollapsing(adapted) == adapted)
    }

    @Test func veryNarrowPinRespectsMinimumSize() {
        let result = PinThumbnailSizing.restoredSize(CGSize(width: 141, height: 1700), content: CGSize(width: 141, height: 1676),
                                                    minimum: CGSize(width: 140, height: 100), available: CGSize(width: 800, height: 520))
        #expect(result == CGSize(width: 140, height: 520))
    }
}
