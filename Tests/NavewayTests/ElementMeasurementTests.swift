import AppKit
import Testing
@testable import Naveway

struct ElementMeasurementTests {
    private let frame = CGRect(x: 0, y: 0, width: 240, height: 180)
    private let search = CGRect(x: 12, y: 10, width: 216, height: 160)
    private let button = CGRect(x: 42, y: 50, width: 136, height: 73)

    private func sample(width: Int = 240, height: Int = 180, transparent: Bool = false,
                        paint: (CGContext) -> Void) throws -> CGImage {
        let cg = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        if !transparent {
            cg.setFillColor(CGColor(gray: 1, alpha: 1))
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        cg.setFillColor(CGColor(gray: 0, alpha: 1))
        paint(cg)
        return try #require(cg.makeImage())
    }

    private func measure(_ image: CGImage, in box: CGRect, expecting expected: CGRect?, tolerance: Int = 0) throws {
        let screen = ElementMeasurement.display(try MeasurementPixels(image))
        let editor = ElementMeasurement.image(image)
        #expect(screen.enclosed(in: box, tolerance: tolerance) == expected)
        #expect(editor.enclosed(in: box, tolerance: tolerance) == expected)
    }

    @Test func draggingAroundTextMeasuresItsButtonAndClickKeepsTheOriginalCrossSections() throws {
        let text = CGRect(x: 87, y: 84, width: 69, height: 12)
        let image = try sample { cg in
            cg.fill(button)
            cg.setFillColor(CGColor(gray: 1, alpha: 1))
            cg.fill(text)
        }
        try measure(image, in: search, expecting: button, tolerance: 10)
        let anchor = CGPoint(x: 0.5, y: 0.5)
        var mark = AnnotationMark(tool: .measure, start: anchor, end: anchor)
        mark.style.measurement = .automatic
        #expect(AnnotationMeasurement.resolve(mark, source: image)?.shape == .area(text))
        mark = AnnotationMark(tool: .measure, start: CGPoint(x: 0.95, y: 0.95),
                              end: CGPoint(x: 0.05, y: 0.05), style: mark.style)
        let result = try #require(AnnotationMeasurement.resolve(mark, source: image))
        #expect(result.shape == .area(button) && result.label == "136 × 73 px · (42, 50)")
    }

    @Test func offCenterIconWinsOverSmallerGlintsAndExternalContent() throws {
        let icon = CGRect(x: 147, y: 31, width: 32, height: 48)
        let image = try sample { cg in
            cg.fill(icon)
            cg.fill(CGRect(x: 20, y: 90, width: 4, height: 4))
            cg.fill(CGRect(x: 115, y: 40, width: 1, height: 1))
            cg.fill(CGRect(x: 0, y: 0, width: 10, height: 180))
        }
        try measure(image, in: search, expecting: icon)
        try measure(image, in: CGRect(x: 134, y: 12, width: 57, height: 90), expecting: icon)
    }

    @Test func frameWithTransparentInteriorMeasuresOutsideEdgesIncludingAlpha() throws {
        let image = try sample(transparent: true) { cg in
            cg.fill(button)
            cg.clear(button.insetBy(dx: 1, dy: 1))
            cg.fill(CGRect(x: 77, y: 73, width: 72, height: 21))
        }
        try measure(image, in: frame, expecting: button, tolerance: 8)
        try measure(image, in: search, expecting: nil, tolerance: 255)
    }

    @Test func shadowToleranceChangesOnlyTheOuterBounds() throws {
        let shadow = button.insetBy(dx: -3, dy: -5)
        let image = try sample { cg in
            cg.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 247.0 / 255.0, alpha: 1))
            cg.fill(shadow)
            cg.setFillColor(CGColor(gray: 0, alpha: 1))
            cg.fill(button)
        }
        try measure(image, in: search, expecting: shadow, tolerance: 7)
        try measure(image, in: search, expecting: button, tolerance: 8)
    }

    @Test func clippedAndBlankSelectionsFallBackToColorSpans() throws {
        let image = try sample { cg in cg.fill(button) }
        try measure(image, in: CGRect(x: 72, y: 30, width: 140, height: 113), expecting: nil)
        try measure(image, in: button.insetBy(dx: 4, dy: 6), expecting: nil)
        try measure(image, in: CGRect(x: 1, y: 1, width: 2, height: 2), expecting: nil)
        try measure(image, in: CGRect(x: -1, y: 10, width: 180, height: 100), expecting: nil)
        var mark = AnnotationMark(tool: .measure, start: CGPoint(x: 0.25, y: 0.4), end: CGPoint(x: 0.5, y: 0.6))
        mark.style.measurement = .automatic
        #expect(AnnotationMeasurement.resolve(mark, source: image)?.shape == .area(CGRect(x: 60, y: 72, width: 60, height: 36)))
    }

    @Test func dominantBorderIsRequiredToInferABackground() throws {
        let image = try sample { cg in
            cg.fill(CGRect(x: 0, y: 0, width: 120, height: 180))
            cg.fill(CGRect(x: 142, y: 80, width: 30, height: 20))
        }
        try measure(image, in: search, expecting: nil)
    }

    @Test func diagonalEdgesStayConnectedAndRetainPixelCoordinates() throws {
        let image = try sample { cg in
            for x in 0..<29 {
                cg.fill(CGRect(x: 80 + x, y: 40 + x, width: 1, height: 1))
            }
        }
        try measure(image, in: search, expecting: CGRect(x: 80, y: 40, width: 29, height: 29))
    }

    @Test func narrowBorderCrossingMultipleStripsKeepsUnroundedPixelEdges() throws {
        let outer = CGRect(x: 49, y: 331, width: 876, height: 911)
        let image = try sample(width: 1024, height: 1301) { cg in
            cg.fill(outer)
            cg.setFillColor(CGColor(gray: 1, alpha: 1))
            cg.fill(outer.insetBy(dx: 1, dy: 1))
        }
        try measure(image, in: CGRect(x: 15, y: 11, width: 1001, height: 1281), expecting: outer)
    }

    @MainActor @Test func rulerReadsTheSameLastRetinaPixelAsTheMagnifier() throws {
        let image = try sample { cg in
            cg.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            cg.fill(CGRect(x: 239, y: 179, width: 1, height: 1))
        }
        let screen = CaptureDisplay(id: 1, permanentID: "fixture", name: "Retina", frame: CGRect(x: 0, y: 0, width: 120, height: 90),
                                    pixels: CGSize(width: 240, height: 180))
        let point = CGPoint(x: 119.9, y: 89.9)
        #expect(CapturePixelRequest(point: point, display: screen)?.pixel == CGPoint(x: 239, y: 179))
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        var copied: String?
        var captured: CGRect?
        let view = RegionOverlayView(display: screen, mode: .element(try MeasurementPixels(image), 0, includesHexPrefix: true),
                                     outline: .init(), copyColor: { copied = $0 }, finish: { captured = $0 })
        panel.contentView = view
        let move = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
        view.mouseMoved(with: move)
        for flags: NSEvent.ModifierFlags in [[], .command, .option, .function, .control] {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                                                     windowNumber: panel.windowNumber, context: nil, characters: "c",
                                                     charactersIgnoringModifiers: "c", isARepeat: flags.isEmpty, keyCode: 8))
            view.keyDown(with: key)
            #expect(copied == nil)
        }
        for (code, characters) in [(UInt16(8), "c"), (36, "\r")] {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                                   windowNumber: panel.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            view.keyDown(with: key)
        }
        #expect(copied == "#FF0000")
        #expect(captured == CGRect(x: 239, y: 179, width: 1, height: 1))
    }
}
