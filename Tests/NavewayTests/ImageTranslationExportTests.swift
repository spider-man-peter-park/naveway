import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct ImageTranslationExportTests {
    private func source(width: Int = 320, height: Int = 240) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height,
                                           bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: height - 8, width: width, height: 8))
        return try #require(context.makeImage())
    }

    private func decode(_ bytes: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func translation(_ text: String, in box: CGRect) -> ImageTranslationResult {
        let placed = ImageTranslationRegion(id: "a", source: "First", bounds: box)
        let missing = ImageTranslationRegion(id: "b", source: "Second",
                                              bounds: CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.1))
        return ImageTranslationResult(regions: [placed, missing], responses: [(id: placed.id, text: text)])
    }

    @Test func threeLinesFitWithoutPaintingOverTheUntranslatedRegion() throws {
        let result = translation("AAA\nBBB\nCCC", in: CGRect(x: 0.125, y: 0.5, width: 0.75, height: 0.375))
        let overlay = try ImageTranslationPreview(image: source(), result: result)
        #expect(!overlay.hasClippedText)
        let displayed = try MeasurementPixels(overlay.image)
        let exported = try MeasurementPixels(decode(overlay.pngData()))
        var bands = 0
        var previous = false
        var mismatch = 0
        for y in 0..<exported.height {
            var foundInk = false
            for x in 0..<exported.width {
                let pixel = exported.rgba(x: x, y: y)
                if pixel != displayed.rgba(x: x, y: y) { mismatch += 1 }
                if pixel.y > 128 { foundInk = true }
            }
            if foundInk && !previous { bands += 1 }
            previous = foundInk
        }
        #expect(mismatch == 0)
        #expect(bands == 3)
        #expect(exported.hex(at: CGPoint(x: 200, y: 27)) == "#000000")
        #expect(exported.hex(at: CGPoint(x: 200, y: 26)) == "#FF0000")
        #expect(exported.hex(at: CGPoint(x: 200, y: 200)) == "#FF0000")
        #expect(exported.hex(at: CGPoint(x: 200, y: 2)) == "#0000FF")
    }

    @Test func overlappingOCRBoxesKeepUntranslatedPixelsInPreviewAndExport() throws {
        let translated = ImageTranslationRegion(id: "a", source: "First",
            bounds: CGRect(x: 0.125, y: 0.375, width: 0.75, height: 0.25))
        let missing = ImageTranslationRegion(id: "b", source: "Second",
            bounds: CGRect(x: 0.125, y: 0.5, width: 0.375, height: 0.125))
        let image = try source()
        let original = try MeasurementPixels(image)
        for regions in [[translated, missing], [missing, translated]] {
            let result = ImageTranslationResult(regions: regions, responses: [(id: "a", text: "保存副本")])
            let preview = try ImageTranslationPreview(image: image, result: result)
            #expect(!preview.hasClippedText && result.hasMissingTranslations)
            #expect(result.copyText == "保存副本")
            for raster in [preview.image, try decode(preview.pngData())] {
                let pixels = try MeasurementPixels(raster)
                var changed = 0
                for y in 90..<120 {
                    for x in 40..<160 where pixels.rgba(x: x, y: y) != original.rgba(x: x, y: y) { changed += 1 }
                }
                #expect(changed == 0)
                #expect(pixels.hex(at: CGPoint(x: 260, y: 140)) == "#000000")
            }
        }
    }

    @Test func reflowsAllTranslatedGlyphsBetweenUntranslatedLabels() throws {
        let full = ImageTranslationRegion(id: "line", source: "Save a copy",
            bounds: CGRect(x: 0, y: 0.25, width: 1, height: 0.5))
        let safe = ImageTranslationRegion(id: "line", source: full.source,
            bounds: CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.5))
        let left = ImageTranslationRegion(id: "left", source: "ID",
            bounds: CGRect(x: 0, y: 0.25, width: 0.125, height: 0.5))
        let right = ImageTranslationRegion(id: "right", source: "REF 079",
            bounds: CGRect(x: 0.625, y: 0.25, width: 0.375, height: 0.5))
        let image = try source(width: 640, height: 240)
        let answers = [(id: Optional("line"), text: "保存副本")]
        let expected = try ImageTranslationPreview(image: image, result: .init(regions: [safe], responses: answers))
        let reference = try MeasurementPixels(expected.image)
        for rows in [[left, full, right], [right, full, left]] {
            let preview = try ImageTranslationPreview(image: image, result: .init(regions: rows, responses: answers))
            #expect(!preview.hasClippedText)
            for raster in [preview.image, try decode(preview.pngData())] {
                let actual = try MeasurementPixels(raster)
                var mismatch = 0
                for y in 60..<180 {
                    for x in 80..<400 where actual.rgba(x: x, y: y) != reference.rgba(x: x, y: y) { mismatch += 1 }
                }
                #expect(mismatch == 0)
            }
        }
        let covered = ImageTranslationRegion(id: "all", source: "Untranslated", bounds: full.bounds)
        let hidden = try ImageTranslationPreview(image: image, result: .init(regions: [full, covered], responses: answers))
        #expect(hidden.hasClippedText)
        #expect(hidden.result.copyText == "保存副本")
    }

    @Test func estimatedLineMasksCoverTallGlyphsWithoutMovingTextOrCoveringMissingRows() throws {
        // The upper edge of "Save a copy" was 4.6 pixels above the local OCR line on a 720 × 360 image.
        let box = CGRect(x: 61.4 / 720, y: (360 - 239.6 - 43.75) / 360, width: 289.2 / 720, height: 43.75 / 360)
        let row = ImageTranslationRegion(id: "a", source: "Save a copy", bounds: box, estimatedLineHeight: true)
        let adjacent = ImageTranslationRegion(id: "b", source: "Keep", bounds:
            CGRect(x: 0.125, y: 60.0 / 360, width: 0.25, height: 16.0 / 360))
        let image = try source(width: 720, height: 360)
        func render(_ line: ImageTranslationRegion) throws -> MeasurementPixels {
            let result = ImageTranslationResult(regions: [line, adjacent], responses: [(id: "a", text: "保存副本")])
            let raster = try ImageTranslationPreview.pngData(image: image, result: result)
            return try MeasurementPixels(decode(raster))
        }
        let local = try render(row)
        #expect(local.hex(at: CGPoint(x: 78, y: 235)) == "#000000")
        #expect(local.hex(at: CGPoint(x: 78, y: 232)) == "#FF0000")
        #expect(local.hex(at: CGPoint(x: 110, y: 285)) == "#FF0000")
        #expect(local.hex(at: CGPoint(x: 300, y: 285)) == "#000000")
        let plugin = try render(.init(id: row.id, source: row.source, bounds: box))
        #expect(plugin.hex(at: CGPoint(x: 78, y: 235)) == "#FF0000")
        for y in 240...282 {
            let same = (62...350).allSatisfy { local.rgba(x: $0, y: y) == plugin.rgba(x: $0, y: y) }
            #expect(same)
        }
    }

    @Test func constrainedOverlayKeepsAllTextForCopyAndSignalsClipping() throws {
        let fullText = String(repeating: "全文\n", count: 80)
        let result = translation(fullText, in: CGRect(x: 0.2, y: 0.25, width: 0.125, height: 0.05))
        let overlay = try ImageTranslationPreview(image: source(), result: result)
        let output = ImageTranslationOutput.overlay(overlay)
        #expect(overlay.hasClippedText)
        #expect(output.copyText == fullText)
        #expect(output.sourceText == "First\nSecond")
    }

    @Test func wideImageUsesBoundedRecognitionAndPreservesExportResolutionForBothServices() throws {
        let input = try CaptureExport.png(source(width: 5_120, height: 256), dpi: nil)
        let page = try ImageTranslationPage.load(input)
        let hosted = try BobHostedImageTranslation(.init(sourceText: "test", text: "译文", image: input))
        let result = translation("翻译", in: CGRect(x: 0.2, y: 0.25, width: 0.6, height: 0.5))
        let overlay = try ImageTranslationPreview(image: page.raster.output, result: result)
        #expect(page.image.width == 4_096 && hosted.image.width == 4_096)
        #expect(!page.raster.reduced && !hosted.reduced)
        for output in [ImageTranslationOutput.hosted(hosted), .overlay(overlay)] {
            let image = try decode(output.pngData())
            #expect(image.width == 5_120 && image.height == 256)
        }
    }

    @Test func rotatedSourceAndHostedResponseUseTheSameUprightPixels() throws {
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try source(width: 5_120, height: 128),
                                   [kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let page = try ImageTranslationPage.load(bytes as Data)
        let hosted = try BobHostedImageTranslation(.init(sourceText: "", text: "", image: bytes as Data))
        #expect(page.image.height == 4_096 && hosted.image.height == 4_096)
        let output = try decode(hosted.pngData())
        for image in [page.raster.output, output] {
            try #require(image.width == 128 && image.height == 5_120)
            let pixels = try MeasurementPixels(image)
            #expect(pixels.rgba(x: 2, y: 100).x > 240)
            #expect(pixels.rgba(x: 125, y: 100).z > 240)
        }
    }

    @Test func overlongImageKeepsTheBoundedRasterAndReportsReduction() throws {
        let input = try CaptureExport.png(source(width: 33_000, height: 64), dpi: nil)
        let page = try ImageTranslationPage.load(input)
        #expect(page.raster.reduced)
        #expect(page.image.width == 4_096 && page.raster.output.width == 4_096)
    }

    @Test func cancellationBeforeRenderingProducesNoOverlay() async throws {
        let image = try source()
        let result = translation("test", in: CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.5))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ImageTranslationPreview(image: image, result: result)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @MainActor @Test func bothExportRoutesRejectChangedFilesAndSupportRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("合成图 #1.png")
        let image = try source()
        let translated = translation("test", in: CGRect(x: 0.2, y: 0.6, width: 0.4, height: 0.2))
        let overlay = try ImageTranslationPreview(image: image, result: translated)
        let bytes = try CaptureExport.png(image, dpi: nil)
        let hosted = try BobHostedImageTranslation(.init(sourceText: "test", text: "译文", image: bytes))
        for output in [ImageTranslationOutput.overlay(overlay), .hosted(hosted)] {
            let writer = ImageTranslationExport()
            let later = Data("another application".utf8)
            var outcomes: [Result<Void, Error>] = []
            writer.save(output, to: url) { outcomes.append($0) }
            writer.save(output, to: url) { outcomes.append($0) }
            #expect(writer.isSaving && ImageTranslationExport.hasPendingSave)
            try later.write(to: url, options: .atomic)
            await writer.finishWriting()
            try #require(outcomes.count == 1)
            #expect(throws: CaptureExport.Failure.destinationChanged) { try outcomes[0].get() }
            #expect(try Data(contentsOf: url) == later)
            writer.save(output, to: url) { outcomes.append($0) }
            writer.cancel()
            await writer.finishWriting()
            try #require(outcomes.count == 2)
            #expect(throws: CancellationError.self) { try outcomes[1].get() }
            #expect(try Data(contentsOf: url) == later)
            writer.save(output, to: url) { outcomes.append($0) }
            await writer.finishWriting()
            try #require(outcomes.count == 3)
            try outcomes[2].get()
            #expect(!writer.isSaving && !ImageTranslationExport.hasPendingSave)
            #expect(try Data(contentsOf: url) == output.pngData())
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [url.lastPathComponent])
    }
}
