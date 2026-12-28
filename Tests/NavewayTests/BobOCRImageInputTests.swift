import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct BobOCRImageInputTests {
    @Test func largeYoudaoImageIsResizedBeforeUploadWithMatchingPixelDimensions() throws {
        let original = try fixture(width: 4096, height: 1024)
        let image = try BobOCRImageInput(original, serviceID: BundledServices.youdaoOCR.id)
        #expect(image.width == 2047 && abs(image.height - 512) <= 1)
        #expect(image.data.base64EncodedString().count < 1_000_000)
        let decoded = try #require(CGImageSourceCreateWithData(image.data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(decoded, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == image.width)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == image.height)
        let other = try BobOCRImageInput(original, serviceID: "fixture.other.ocr")
        #expect(other.width == 4096 && other.height == 1024 && other.data == original)
    }

    @Test func youdaoKeepsSuitableInputAndRejectsAnUnusableAspectRatio() throws {
        let original = try fixture(width: 300, height: 200)
        let image = try BobOCRImageInput(original, serviceID: BundledServices.youdaoOCR.id)
        #expect(image.data == original && image.width == 300 && image.height == 200)
        let thinImage = try fixture(width: 4000, height: 12)
        #expect(throws: BobPluginFailure.self) { try BobOCRImageInput(thinImage, serviceID: BundledServices.youdaoOCR.id) }
    }

    @Test func volcenginePreparesLargeAndRotatedImagesAtTheirActualUploadDimensions() throws {
        let original = try fixture(width: 4096, height: 1024)
        let large = try BobOCRImageInput(original, serviceID: BundledServices.volcengineOCR.id)
        let rotated = try BobOCRImageInput(fixture(width: 300, height: 800, orientation: 6),
                                           serviceID: BundledServices.volcengineOCR.id)
        #expect(large.width == 2048 && large.height == 512)
        #expect(rotated.width == 800 && rotated.height == 300)
        for image in [large, rotated] {
            let source = try #require(CGImageSourceCreateWithData(image.data as CFData, nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(decoded.width == image.width && decoded.height == image.height)
            let encoded = image.data.base64EncodedData()
            let escapes = encoded.filter { [UInt8(0x2b), 0x2f, 0x3d].contains($0) }.count
            #expect(13 + encoded.count + 2 * escapes <= 8 * 1024 * 1024)
        }
    }

    @Test func volcengineUpscalesSmallCropsWithoutChangingTheirNormalizedPositions() throws {
        let input = try BobOCRImageInput(fixture(width: 180, height: 120), serviceID: BundledServices.volcengineOCR.id)
        #expect(input.width == 384 && input.height == 256)
        let box = BobOCRLayout.Bounds(minX: 0.25, minY: 0.125, maxX: 0.75, maxY: 0.5)
        let layout = BobOCRLayout(lines: [.init(text: "fixture", bounds: box)], regions: nil)
        #expect(ImageTranslationRecognition(layout: input.positionsInOriginalImage(layout)).regions.first?.bounds
            == CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.375))
    }

    @Test func imageTranslationReducesOversizedRastersWithoutDistortingThem() throws {
        let width = 4096, height = 3072
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let raster = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let upload = try BobOCRImageInput.imageTranslationData(raster)
        #expect(upload.count <= 6 * 1024 * 1024 - 1024)
        let source = try #require(CGImageSourceCreateWithData(upload as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width < width)
        #expect(decoded.width * height == decoded.height * width)
    }

    private func fixture(width: Int, height: Int, orientation: Int = 1) throws -> Data {
        let context = try #require(ScrollStitch.bitmap(width: width, height: height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let raster = try #require(context.makeImage())
        let output = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, raster, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(encoder))
        return output as Data
    }
}
