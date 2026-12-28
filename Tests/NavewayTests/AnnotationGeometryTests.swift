import AppKit
import Testing
@testable import Naveway

struct AnnotationGeometryTests {
    private let size = CGSize(width: 480, height: 120)

    private func fixture() throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 640,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for x in stride(from: 0, to: 160, by: 4) { ctx.fill(CGRect(x: x, y: 0, width: 2, height: 120)) }
        return try #require(ctx.makeImage())
    }

    private func tip(_ style: AnnotationStyle, tool: AnnotationTool = .arrow,
                     x: CGFloat = 0.4, y: CGFloat = 0.5, dx: CGFloat = 42, dy: CGFloat = 27,
                     shift: Bool = false) -> CGPoint {
        let start = CGPoint(x: x, y: y)
        let destination = CGPoint(x: x + dx / size.width, y: y + dy / size.height)
        let mark = AnnotationMark(tool: tool, start: start, end: destination, style: style)
        let end = mark.endpoint(for: destination, in: size, holdingShift: shift)
        return CGPoint(x: (end.x - start.x) * size.width, y: (end.y - start.y) * size.height)
    }

    @Test func shiftSnapsLinesAndArrowsInPixelSpaceOnly() {
        for tool in [AnnotationTool.line, .arrow, .pen, .rectangle, .text, .measure] {
            let free = tip(.init(), tool: tool)
            #expect(abs(free.x - 42) < 1e-8 && abs(free.y - 27) < 1e-8)
            let snapped = tip(.init(), tool: tool, shift: true)
            if tool == .line || tool == .arrow {
                #expect(abs(snapped.x - snapped.y) < 1e-8)
                #expect(abs(hypot(snapped.x, snapped.y) - hypot(free.x, free.y)) < 1e-8)
            } else {
                #expect(snapped == free)
            }
        }
    }

    @Test func incrementsWorkClockwiseAndCounterclockwiseIncludingCardinalAxes() {
        for step in [15, 30, 45, 90] {
            let style = AnnotationStyle(angle: .increment(step))
            for degrees in stride(from: -180, to: 180, by: step) {
                let target = CGFloat(degrees) * .pi / 180
                let result = tip(style, dx: 31 * cos(target + 0.07), dy: 31 * sin(target + 0.07))
                #expect(abs(result.x - 31 * cos(target)) < 1e-8)
                #expect(abs(result.y - 31 * sin(target)) < 1e-8)
            }
        }
    }

    @Test func fixedAngleUsesDragLengthAndClipsAlongTheRay() {
        let style = AnnotationStyle(angle: .fixed, fixedDegrees: 30)
        let ordinary = tip(style, dx: -24, dy: -32, shift: true)
        #expect(abs(ordinary.x - 20 * sqrt(3)) < 1e-8 && abs(ordinary.y - 20) < 1e-8)
        let clipped = tip(style, x: 0.99, dx: -60, dy: 0)
        #expect(abs(clipped.x - 4.8) < 1e-8 && abs(clipped.y - 4.8 / sqrt(3)) < 1e-8)
        #expect(tip(style, x: 1, dx: -10) == .zero)
        #expect(tip(style, dx: 0, dy: 0) == .zero)
        let up = tip(AnnotationStyle(angle: .fixed, fixedDegrees: 270), dx: 12, dy: 5)
        #expect(up.x == 0 && abs(up.y + 13) < 1e-8)
    }


    private func box(_ tool: AnnotationTool) -> AnnotationMark {
        AnnotationMark(tool: tool, start: CGPoint(x: 0.75, y: 0.75), end: CGPoint(x: 0.25, y: 0.25))
    }

    @Test func cornerLimitsPreserveSquareDefaultsAndDoNotRoundOtherTools() {
        let bounds = CGRect(x: 40, y: 30, width: 80, height: 60), corner = CGPoint(x: 42, y: 32)
        var style = AnnotationStyle()
        for radius: CGFloat in [0, -1, .nan, .infinity] {
            style.cornerRadii[.rectangle] = radius
            #expect(style.rectangle(bounds, for: .rectangle).contains(corner))
        }
        style.cornerRadii[.rectangle] = 256
        let path = style.rectangle(bounds, for: .rectangle)
        #expect(!path.contains(corner))
        #expect(path.contains(CGPoint(x: 70, y: 31)))
        #expect(path == CGPath(roundedRect: bounds, cornerWidth: 30, cornerHeight: 30, transform: nil))
        #expect(style.rectangle(bounds, for: .mosaic).contains(corner))
        #expect(style.rectangle(bounds, for: .highlighter).contains(corner))
    }

    @Test func nonRectangularMasksIgnoreStoredCornerRadius() {
        for tool in [AnnotationTool.mosaic, .highlighter] {
            for mask in [AnnotationStyle.Mask.ellipse, .brush] {
                var mark = box(tool)
                mark.style.mask = mask
                let baseline = mark.maskPath(in: size, unit: 2)
                mark.style.cornerRadii[tool] = 18
                #expect(baseline == mark.maskPath(in: size, unit: 2))
            }
        }
    }

    @Test func roundedEffectsKeepTheCornersAndCoverTheCenterWhenDrawnBackwards() throws {
        let image = try fixture(), source = try MeasurementPixels(image)
        for tool in [AnnotationTool.rectangle, .mosaic, .highlighter] {
            var mark = box(tool)
            mark.style.filled = true
            mark.style.blockSize = 12
            mark.style.cornerRadii[tool] = 26
            let result = try MeasurementPixels(#require(AnnotationDrawing.render(image, marks: [mark])))
            for x in [42, 43, 116, 117] {
                for y in [32, 87] {
                    #expect(result.rgba(x: x, y: y) == source.rgba(x: x, y: y))
                }
            }
            #expect((72..<88).contains { result.rgba(x: $0, y: 60) != source.rgba(x: $0, y: 60) })
        }
    }

    @Test func resetDoesNotChangeEarlierAnnotationsOrTheirExport() throws {
        var edits = AnnotationEdits(), mark = box(.rectangle)
        mark.style.filled = true
        mark.style.cornerRadii[.rectangle] = 28
        edits.append(mark)
        mark.style.cornerRadii[.rectangle] = 0
        edits.append(mark)
        edits.undo()
        let image = try fixture(), source = try MeasurementPixels(image)
        let rounded = try #require(AnnotationDrawing.render(image, marks: edits.marks))
        let data = try CaptureExport.png(rounded, dpi: 144)
        let decoded = try #require(NSBitmapImageRep(data: data)?.cgImage)
        let result = try MeasurementPixels(decoded)
        #expect(result.rgba(x: 42, y: 32) == source.rgba(x: 42, y: 32))
        #expect(result.rgba(x: 80, y: 32) != source.rgba(x: 80, y: 32))
        edits.redo()
        let both = try MeasurementPixels(#require(AnnotationDrawing.render(image, marks: edits.marks)))
        #expect(both.rgba(x: 42, y: 32) != source.rgba(x: 42, y: 32))
        #expect(edits.marks.map { $0.style.cornerRadii[.rectangle] } == [28, 0])
    }

    @Test func lineAndArrowExportsFollowTheFixedAxis() throws {
        let image = try fixture(), source = try MeasurementPixels(image)
        for tool in [AnnotationTool.line, .arrow] {
            var mark = AnnotationMark(tool: tool, start: CGPoint(x: 0.25, y: 0.5), end: CGPoint(x: 0.75, y: 0.625))
            mark.style.angle = .fixed
            mark.end = mark.endpoint(for: mark.end, in: CGSize(width: 160, height: 120), holdingShift: false)
            let result = try MeasurementPixels(#require(AnnotationDrawing.render(image, marks: [mark])))
            #expect(result.rgba(x: 80, y: 60) != source.rgba(x: 80, y: 60))
            #expect(result.rgba(x: 80, y: 67) == source.rgba(x: 80, y: 67))
        }
    }
}
