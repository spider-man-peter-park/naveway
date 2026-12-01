import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct ScrollStitchTests {
    @Test func combinesPixelDataInBothDirections() throws {
        for direction in ScrollDirection.allCases {
            let source = try makeImage()
            let initial = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
            let nextRect = direction == .down
                ? CGRect(x: 0, y: 15, width: 30, height: 30)
                : CGRect(x: 15, y: 0, width: 30, height: 30)
            let second = try #require(source.cropping(to: nextRect))
            let combined = try ScrollStitch.append(combined: initial, previous: initial, next: second,
                                                   direction: direction)
            let expected = try #require(source.cropping(to: CGRect(x: 0, y: 0,
                width: direction == .down ? 30 : 45, height: direction == .down ? 45 : 30)))
            #expect(combined.width == expected.width)
            #expect(combined.height == expected.height)
            #expect(try pixels(combined) == pixels(expected))
        }
    }

    @Test func rejectsOverlapWhenOnlySampledColumnsMatch() throws {
        let first = try makeImage(width: 800, height: 64) { x, y in
            [UInt8(x % 250), UInt8(y), 0, 255]
        }
        let second = try makeImage(width: 800, height: 64) { x, y in
            [UInt8(x % 250), UInt8(y + 16), x.isMultiple(of: 10) ? 0 : 255, 255]
        }
        #expect(throws: ScrollStitch.StitchError.overlap) {
            _ = try ScrollStitch.append(combined: first, previous: first, next: second, direction: .down)
        }
    }

    @Test func keepsExistingOverlapAndEnforcesInitialFrameBudget() throws {
        let source = try makeImage()
        let first = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
        let next = try #require(source.cropping(to: CGRect(x: 0, y: 15, width: 30, height: 30)))
        let original = try makeImage(width: 30, height: 30) { x, y in
            [UInt8(x), UInt8(y), 255, 255]
        }
        let stitched = try ScrollStitch.append(combined: original, previous: first, next: next, direction: .down)
        let existing = try #require(stitched.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
        #expect(try pixels(existing) == pixels(original))
        try ScrollStitch.validateFrame(width: 10_000, height: 5_000)
        #expect(throws: ScrollStitch.StitchError.limit) {
            try ScrollStitch.validateFrame(width: 10_001, height: 5_000)
        }
        #expect(throws: ScrollStitch.StitchError.limit) {
            try ScrollStitch.validateFrame(width: 30_001, height: 1)
        }
    }

    @Test func automaticScrollComparesEveryPixelBeforeReportingNoMovement() throws {
        let before = try makeImage()
        let copy = try makeImage()
        let oneChanged = try makeImage { x, y in
            if x == 4 && y == 7 { return [255, 255, 255, 255] }
            return [UInt8(5 * x), UInt8(5 * y), UInt8(x + y), 255]
        }
        #expect(try ScrollStitch.samePixels(before, copy))
        #expect(try !ScrollStitch.samePixels(before, oneChanged))
    }

    @Test func targetPointUsesQuartzDisplayCoordinatesWithoutRetinaMultiplication() {
        let region = CGRect(x: 0.2, y: 0.25, width: 0.4, height: 0.5)
        let left = CGRect(x: -1280, y: -100, width: 1280, height: 800)
        #expect(AutomaticScrollTarget.point(for: region, displayBounds: left) == CGPoint(x: -768, y: 300))
        #expect(AutomaticScrollTarget.point(for: CGRect(x: 0.95, y: 0, width: 0.2, height: 1), displayBounds: left) == nil)
        let a = AutomaticScrollTarget(pid: 4, windowID: 10, point: .zero)
        #expect(a != AutomaticScrollTarget(pid: 4, windowID: 12, point: .zero))
    }

    private func makeImage(width: Int = 45, height: Int = 45,
                           pixel: (Int, Int) -> [UInt8] = { x, y in [UInt8(5 * x), UInt8(5 * y), UInt8(x + y), 255] }) throws -> CGImage {
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width { bytes.append(contentsOf: pixel(x, y)) }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 4 * width, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixels(_ image: CGImage) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * image.height)
    }
}
