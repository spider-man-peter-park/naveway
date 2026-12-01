import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct ImageTextRecognitionTests {
    @Test func readsTextFromGeneratedImage() async throws {
        let text = "HELLO WORLD"
        let width = 800
        let height = 200
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let textAttributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 76, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        context.textPosition = CGPoint(x: 40, y: 70)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: textAttributes)), context)
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        try #require(CGImageDestinationFinalize(output))
        let recognized = try await ImageTextRecognition.recognize(data as Data)
        #expect(recognized.trimmingCharacters(in: .whitespacesAndNewlines) == text)
    }

    @Test func readsQRCodePayload() async throws {
        let payload = "https://example.com/naveway"
        let recognized = try await ImageTextRecognition.recognize(try qrImage(payload))
        #expect(recognized.split(separator: "\n").contains(Substring(payload)))
    }

    @Test func multiImageQROfflineRecognitionKeepsOrderAndContinuesAfterInvalidFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("First.png")
        let broken = folder.appendingPathComponent("Broken.png")
        let last = folder.appendingPathComponent("Last.png")
        let firstPayload = "https://example.com/first"
        let lastPayload = "https://example.com/last"
        try qrImage(firstPayload).write(to: first)
        try Data([1, 2, 3]).write(to: broken)
        try qrImage(lastPayload).write(to: last)

        let batch = try await ImageTextRecognition.recognizeFiles([first, broken, last], mode: .qrOnly)
        #expect(batch.texts == [firstPayload, lastPayload])
        #expect(batch.text == firstPayload + "\n\n" + lastPayload)
        #expect(batch.failures.map(\.name) == ["Broken.png"])
    }

    private func qrImage(_ payload: String) throws -> Data {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        let output = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let image = try #require(context.createCGImage(output, from: output.extent))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func rejectsUnreadableImage() async {
        await #expect(throws: (any Error).self) {
            try await ImageTextRecognition.recognize(Data([1, 2, 3]))
        }
    }
}
