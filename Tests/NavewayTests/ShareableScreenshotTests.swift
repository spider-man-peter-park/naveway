import AppKit
import CoreTransferable
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct ShareableScreenshotTests {
    @Test func systemShareProviderDeliversTheOriginalPNG() async throws {
        let pixels = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(pixels.representation(using: .png, properties: [:]))
        let provider = NSItemProvider()
        provider.register(ShareableScreenshot(png: png))
        #expect(provider.registeredTypeIdentifiers == [UTType.png.identifier])
        let output: Data = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        #expect(output == png)
    }
}
