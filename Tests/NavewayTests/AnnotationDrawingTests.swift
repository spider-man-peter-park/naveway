import AppKit
import Testing
@testable import Naveway

struct AnnotationDrawingTests {
    private func fixture() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        context.setFillColor(gray: 0, alpha: 1)
        for x in stride(from: 0, to: 120, by: 2) { context.fill(CGRect(x: x, y: 0, width: 1, height: 80)) }
        return try #require(context.makeImage())
    }

    // Single-pixel crop uses top-left image coordinates, just like the editing gesture.
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(ctx.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: data, count: 4))
    }

    @Test func marksFollowImageCoordinatesAndPreserveOriginalDimensions() throws {
        let source = try fixture()
        let step = AnnotationMark(tool: .step, start: CGPoint(x: 0.25, y: 0.25), end: .zero, label: "1")
        let result = try #require(AnnotationDrawing.render(source, marks: [step]))
        #expect(result.width == 120 && result.height == 80)
        let top = try pixel(result, x: 36, y: 20)
        #expect(Int(top[0]) > Int(top[1]) + 80)
        let lower = try pixel(result, x: 36, y: 60)
        #expect(lower == (try pixel(source, x: 36, y: 60)))
    }

    @Test func mosaicBlocksFineDetailsWithinSelectionAndMeasureIsTemporary() throws {
        let source = try fixture()
        let selection = AnnotationMark(tool: .mosaic, start: CGPoint(x: 0.1, y: 0.1),
                                       end: CGPoint(x: 0.6, y: 0.5))
        let ruler = AnnotationMark(tool: .measure, start: .zero, end: CGPoint(x: 1, y: 1))
        let result = try #require(AnnotationDrawing.render(source, marks: [selection, ruler]))
        let first = try pixel(result, x: 30, y: 20), second = try pixel(result, x: 31, y: 20)
        #expect(first == second)
        #expect(first[0] > 10 && first[0] < 245)
        let outside = try pixel(result, x: 31, y: 66)
        #expect(outside == (try pixel(source, x: 31, y: 66)))
    }

    @Test func toolsAcceptHorizontalArrowsAndSingleClicks() {
        let a = CGPoint(x: 0.1, y: 0.2), b = CGPoint(x: 0.9, y: 0.2)
        #expect(AnnotationMark(tool: .arrow, start: a, end: b).isValid)
        #expect(!AnnotationMark(tool: .rectangle, start: a, end: b).isValid)
        #expect(!AnnotationMark(tool: .text, start: a, end: a, label: "  ").isValid)
        #expect(AnnotationMark(tool: .step, start: a, end: a).isValid)
    }
}
