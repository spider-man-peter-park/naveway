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

    private func makeImage() throws -> CGImage {
        var bytes: [UInt8] = []
        for y in 0..<45 {
            for x in 0..<45 {
                bytes.append(contentsOf: [UInt8(5 * x), UInt8(5 * y), UInt8(x + y), 255])
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: 45, height: 45, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 180, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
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
