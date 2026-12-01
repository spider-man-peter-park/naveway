import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct CaptureLibraryTests {
    private func png(dpi: Int = 144) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        let image = try #require(ctx.makeImage())
        let properties: [CFString: Int] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(target, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        return data as Data
    }

    @Test func exportRetainsOriginalOrResamplesToNativePoints() throws {
        let source = try png()
        #expect(try CaptureExport.encode(source, format: .png, resolution: .original) == source)
        for mode in [CaptureResolution.points, .half] {
            let jpg = try CaptureExport.encode(source, format: .jpeg, resolution: mode)
            let encoded = try #require(CGImageSourceCreateWithData(jpg as CFData, nil))
            #expect(CGImageSourceGetType(encoded) == UTType.jpeg.identifier as CFString)
            let decoded = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
            #expect(decoded.width == 40 && decoded.height == 20)
        }
    }

    @Test func historyBoundsSpaceAndLeavesUnrelatedFilesAlone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = try png(), other = dir.appendingPathComponent("holiday.png")
        try original.write(to: other)
        let history = CaptureHistory(directory: dir, maxEntries: 3, maxBytes: original.count)
        let a = try await history.add(original), b = try await history.add(original)
        #expect(!FileManager.default.fileExists(atPath: a.path))
        let entries = try await history.entries()
        #expect(entries.map(\.url) == [b])
        #expect(try await history.read(b) == original)
        #expect(FileManager.default.fileExists(atPath: other.path))
        await #expect(throws: CaptureHistory.Failure.self) { try await history.read(other) }
    }

    @MainActor @Test func pinPresentationStartsAtFullOpacityAndRotatesWithoutOverrunning() {
        let pin = FloatingPin(media: .text("hello"), title: "Text")
        for _ in 0..<5 { pin.rotate() }
        #expect(pin.angle == 90)
        pin.setOpacity(0)
        #expect(pin.opacity == 0.25)
        pin.setVisible(false)
        #expect(!pin.visible)
    }
}
