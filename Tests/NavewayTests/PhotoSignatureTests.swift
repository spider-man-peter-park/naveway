import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct PhotoSignatureTests {
    @Test func requiresSimilarColorShapeAndAspectRatio() {
        let blockColors = Array(repeating: 100, count: 12)
        let original = PhotoSignature(difference: 0b10101010, aspect: 1.5, color: [100, 80, 60], blockColors: blockColors)
        #expect(original.resembles(PhotoSignature(difference: 0b10101000, aspect: 1.55, color: [99, 75, 75],
                                                  blockColors: blockColors)))
        #expect(!original.resembles(PhotoSignature(difference: 0b01010101, aspect: 1.5, color: [100, 80, 60],
                                                   blockColors: blockColors)))
        #expect(!original.resembles(PhotoSignature(difference: 0b10101010, aspect: 0.8, color: [100, 80, 60],
                                                   blockColors: blockColors)))
        #expect(!original.resembles(PhotoSignature(difference: 0b10101010, aspect: 1.5, color: [25, 80, 60],
                                                   blockColors: blockColors)))
    }

    @Test func separatesRealImagesWithTheSameColorsInOppositeHalves() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)

        try writeSplitPhoto(at: root.appendingPathComponent("black-top.png"), size: 64, blackOnTop: true)
        try writeSplitPhoto(at: root.appendingPathComponent("white-top.png"), size: 64, blackOnTop: false)
        #expect(try SimilarPhotoReport.scan(root).groups.isEmpty)

        try writeSplitPhoto(at: root.appendingPathComponent("black-top-resized.png"), size: 128, blackOnTop: true)
        let groups = try SimilarPhotoReport.scan(root).groups
        let group = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(Set(group.files.map(\.url.lastPathComponent)) == Set(["black-top.png", "black-top-resized.png"]))
    }

    private func writeSplitPhoto(at url: URL, size: Int, blackOnTop: Bool) throws {
        let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                             bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: blackOnTop ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(gray: blackOnTop ? 0 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: size / 2, width: size, height: size / 2))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
