import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct PanoramaStitchTests {
    @Test func stitchesDiagonallyAndBacktracksToEarlierCoverage() throws {
        let image = try fixture()
        let first = try #require(image.cropping(to: CGRect(x: 5, y: 9, width: 40, height: 40)))
        let diagonal = try #require(image.cropping(to: CGRect(x: 18, y: 20, width: 40, height: 40)))
        let back = try #require(image.cropping(to: CGRect(x: 7, y: 8, width: 40, height: 40)))

        var panorama = try ScrollComposite(first)
        let firstOffset = try ScrollStitch.panoramaOffset(previous: first, next: diagonal)
        #expect(firstOffset == PanoramaOffset(x: 13, y: 11))
        let addedDiagonal = try panorama.append(diagonal)
        #expect(addedDiagonal == .extended)
        #expect(panorama.image.width == 53)
        #expect(panorama.image.height == 51)
        let topLeft = try #require(panorama.image.cropping(to: CGRect(x: 0, y: 0, width: 40, height: 40)))
        #expect(try pixels(topLeft) == pixels(first))
        let right = try #require(panorama.image.cropping(to: CGRect(x: 40, y: 11, width: 13, height: 40)))
        let newRight = try #require(diagonal.cropping(to: CGRect(x: 27, y: 0, width: 13, height: 40)))
        #expect(try pixels(right) == pixels(newRight))

        let addedBack = try panorama.append(back)
        #expect(addedBack == .extended)
        #expect(panorama.image.width == 53)
        #expect(panorama.image.height == 52)
        let repeated = try panorama.append(back)
        #expect(repeated == .unchanged)
    }

    @Test func rejectsAnchorMatchesWithDifferentOverlapPixels() throws {
        let initial = try fixture()
        let altered = try fixture(changed: CGPoint(x: 25, y: 31))
        let left = try #require(initial.cropping(to: CGRect(x: 0, y: 0, width: 40, height: 40)))
        let right = try #require(altered.cropping(to: CGRect(x: 10, y: 12, width: 40, height: 40)))
        var panorama = try ScrollComposite(left)
        #expect(throws: ScrollStitch.StitchError.overlap) {
            _ = try panorama.append(right)
        }
        #expect(panorama.image.width == 40)
        #expect(panorama.image.height == 40)
        #expect(try pixels(panorama.image) == pixels(left))
    }

    @Test func reverseFrameMustMatchEarlierCoverageBeforeItBecomesTheNextAnchor() throws {
        let source = try fixture()
        let changed = try fixture(changed: CGPoint(x: 10, y: 12))
        let first = try #require(source.cropping(to: CGRect(x: 5, y: 9, width: 40, height: 40)))
        let diagonal = try #require(source.cropping(to: CGRect(x: 18, y: 20, width: 40, height: 40)))
        let reverseRect = CGRect(x: 7, y: 8, width: 40, height: 40)
        let conflicting = try #require(changed.cropping(to: reverseRect))
        let clean = try #require(source.cropping(to: reverseRect))

        var panorama = try ScrollComposite(first)
        #expect(try panorama.append(diagonal) == .extended)
        let accepted = panorama.image
        #expect(try ScrollStitch.panoramaOffset(previous: diagonal, next: conflicting) == PanoramaOffset(x: -11, y: -12))
        #expect(throws: ScrollStitch.StitchError.overlap) { try panorama.append(conflicting) }
        #expect(panorama.image === accepted && panorama.initialFrameOrigin == .zero)
        #expect(try panorama.append(clean) == .extended)
        #expect(panorama.initialFrameOrigin == CGPoint(x: 0, y: 1))
        #expect(panorama.image.width == 53 && panorama.image.height == 52)
    }

    private func fixture(changed: CGPoint? = nil) throws -> CGImage {
        var data = Data()
        for y in 0..<75 {
            for x in 0..<75 {
                let marker = changed == CGPoint(x: x, y: y) ? UInt8(255) : UInt8((x + y) % 180)
                data.append(contentsOf: [UInt8(x * 3), UInt8(y * 3), marker, 255])
            }
        }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: 75, height: 75, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 75 * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixels(_ image: CGImage) throws -> Data {
        let context = try #require(ScrollStitch.bitmap(width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * image.height)
    }
}
