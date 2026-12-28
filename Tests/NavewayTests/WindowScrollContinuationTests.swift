import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct WindowScrollContinuationTests {
    private let top = Array(UInt8(200)...204)
    private let bottom = Array(UInt8(240)...245)

    @Test func resumingRequiresNewVerifiedOverlapAndAFreshFinish() throws {
        let first = try fixture(offset: 0), second = try fixture(offset: 15, changeChrome: true)
        var accepted = try WindowBandStitch(first: first, band: band(for: first), direction: .down)
        #expect(try accepted.append(second))
        let original = try #require(try accepted.finish(cancelled: false))
        let frames = accepted.frames

        var pending = accepted
        #expect(try !pending.append(second))
        #expect(try !pending.append(first))
        #expect(try pending.finish(cancelled: false, resumingFrames: frames, confirmed: true) == nil)
        #expect(try !pending.append(second))
        let third = try fixture(offset: 30, changeChrome: true)
        #expect(try pending.append(third))
        #expect(try pending.finish(cancelled: false, resumingFrames: frames) == nil)
        #expect(try pending.finish(cancelled: true, resumingFrames: frames, confirmed: true) == nil)
        let untouched = try #require(try accepted.finish(cancelled: false))
        #expect(accepted.frames == frames && pending.frames == frames + 1)
        #expect(try ScrollStitch.samePixels(untouched, original))

        let extended = try #require(try pending.finish(cancelled: false, resumingFrames: frames, confirmed: true))
        let expected = try image(raster: top + Array(UInt8(0)...59) + bottom)
        #expect(try ScrollStitch.samePixels(extended, expected))
    }

    @Test func resumedReverseStitchKeepsDirectionAndRejectsMismatchedSourcePixels() throws {
        let first = try fixture(offset: 30)
        var accepted = try WindowBandStitch(first: first, band: band(for: first), direction: .up)
        #expect(try accepted.append(fixture(offset: 15)))
        let original = accepted.frames
        var pending = accepted
        #expect(throws: ScrollStitch.StitchError.overlap) { try pending.append(fixture(offset: 80)) }
        #expect(try pending.finish(cancelled: false, resumingFrames: original, confirmed: true) == nil)
        #expect(try pending.append(fixture(offset: 0)))
        let extended = try #require(try pending.finish(cancelled: false, resumingFrames: original, confirmed: true))
        #expect(try ScrollStitch.samePixels(extended, image(raster: top + Array(UInt8(0)...59) + bottom)))
        #expect(accepted.frames == original && pending.direction == .up && pending.band == accepted.band)
    }

    private func band(for image: CGImage) throws -> WindowScrollBand {
        let height = CGFloat(image.height)
        return try #require(WindowScrollBand(start: CGFloat(top.count) / height, end: 1 - CGFloat(bottom.count) / height,
                                             width: image.width, height: image.height))
    }

    private func fixture(offset: Int, changeChrome: Bool = false) throws -> CGImage {
        let header = changeChrome ? Array(top.reversed()) : top
        let footer = changeChrome ? Array(bottom.reversed()) : bottom
        return try image(raster: header + (offset..<(offset + 30)).map(UInt8.init) + footer)
    }

    private func image(raster: [UInt8]) throws -> CGImage {
        let width = 36
        let bytes = Data(raster.flatMap { row in (0..<width).flatMap { [row, UInt8($0 * 3), 80, 255] } })
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: raster.count, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: 4 * width, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
