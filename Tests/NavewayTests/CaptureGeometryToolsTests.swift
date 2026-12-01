import AppKit
import Testing
@testable import Naveway

struct CaptureGeometryToolsTests {
    private func pixelFixture() throws -> CGImage {
        var bytes = [UInt8]()
        for y in 0..<12 {
            for x in 0..<16 {
                let inside = (2..<10).contains(x) && (1..<6).contains(y)
                let green: UInt8 = x == 8 ? 51 : 47
                bytes.append(contentsOf: inside ? [201, green, 8, 255] : [0, 0, 0, 255])
            }
        }
        let data = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: 16, height: 12, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    @Test func findsAsymmetricEdgesAndRespectsColorTolerance() throws {
        let grid = try MeasurementPixels(pixelFixture())
        let point = CGPoint(x: 5, y: 3)
        #expect(grid.hex(at: point) == "#C92F08")
        #expect(grid.span(at: point, tolerance: 0) == CGRect(x: 2, y: 1, width: 6, height: 5))
        #expect(grid.span(at: point, tolerance: 4) == CGRect(x: 2, y: 1, width: 8, height: 5))
        #expect(grid.span(at: point, tolerance: 4, inside: CGRect(x: 4, y: 2, width: 3, height: 2)) == CGRect(x: 4, y: 2, width: 3, height: 2))
        #expect(grid.hex(at: CGPoint(x: 16, y: 11)) == nil)
    }

    @Test func aspectRatioWorksFromBothCornersOnRetina() {
        let display = CaptureDisplay(id: 1, permanentID: "fixture", name: "test", frame: CGRect(x: -100, y: 0, width: 100, height: 100), pixels: CGSize(width: 200, height: 200))
        let from = CGPoint(x: 80, y: 60)
        let rect = CaptureRatio.wide.region(from: from, to: CGPoint(x: 130, y: 100), display: display)
        #expect(rect == CGRect(x: 160, y: 120, width: 32, height: 18))
        let back = CaptureRatio.landscape.region(from: from, to: CGPoint(x: 61,y: 41), display: display)
        #expect(back == CGRect(x: 124, y: 93, width: 36, height: 27))
    }

    @Test func roundedAppearancePreservesInteriorAndUsesActualAlphaAndShadowPixels() throws {
        let original = try pixelFixture()
        let plain = try CaptureAppearance.apply(to: original, radius: 0, shadow: false)
        #expect(plain === original)
        let rounded = try NSBitmapImageRep(cgImage: CaptureAppearance.apply(to: original, radius: 6, shadow: false))
        #expect(rounded.pixelsWide == 16 && rounded.pixelsHigh == 12)
        #expect(rounded.colorAt(x: 0, y: 0)!.alphaComponent < 0.1)
        #expect(rounded.colorAt(x: 8, y: 6)!.alphaComponent == 1)
        let padded = try NSBitmapImageRep(cgImage: CaptureAppearance.apply(to: original, radius: 4, shadow: true))
        #expect(padded.pixelsWide == 52 && padded.pixelsHigh == 48)
        let edge = try #require(padded.colorAt(x: 16, y: 24)?.alphaComponent)
        #expect(edge > 0 && edge < 1)
    }
}
