import AppKit
import CoreTransferable
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct AnnotationDrawingTests {
    @Test func delayedPNGSharingUsesExactlyTheEditsSelectedForExport() async throws {
        let source = try fixture()
        var edits = AnnotationEdits()
        var cover = AnnotationMark(tool: .rectangle, start: .init(x: 0.25, y: 0.25),
                                   end: .init(x: 0.75, y: 0.75), ink: .black)
        cover.style.filled = true
        edits.append(cover)
        let snapshot = ShareableScreenshot.annotated(source, dpi: 144, marks: edits.marks)
        let provider = NSItemProvider()
        provider.register(snapshot)
        edits.undo()
        #expect(edits.marks.isEmpty)
        #expect(provider.registeredTypeIdentifiers == [UTType.png.identifier])
        let data: Data = try await withCheckedThrowingContinuation { reply in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
                if let data { reply.resume(returning: data) }
                else { reply.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
        #expect(image.width == source.width && image.height == source.height)
        #expect(CaptureExport.imageDPI(data) == 144)
        #expect(try pixel(source, x: 61, y: 40) == [255, 255, 255, 255])
        #expect(try pixel(image, x: 61, y: 40) == [0, 0, 0, 255])
        #expect(try pixel(image, x: 15, y: 40) == [255, 255, 255, 255])
    }

    @Test func quickSaveUsesTheManualTemplateAndDoesNotReplaceFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try CaptureSaveFolder(root)
        let original = root.appending(path: "设计 #1.png")
        try Data([42]).write(to: original)
        let mark = AnnotationMark(tool: .line, start: .zero, end: .init(x: 1, y: 1), ink: .red)
        let screenshot = ShareableScreenshot.annotated(try fixture(), dpi: 144, marks: [mark])
        let result = try await screenshot.quickSave(in: folder, filenameTemplate: "设计 #1")
        #expect(result.url.lastPathComponent == "设计 #1-2.png")
        #expect(try Data(contentsOf: result.url) == result.png)
        #expect(try Data(contentsOf: original) == Data([42]))
        #expect(CaptureExport.imageDPI(result.png) == 144)
        let plain = try await ShareableScreenshot(png: result.png).quickSave(in: folder, filenameTemplate: "  ")
        #expect(plain.url.lastPathComponent == "Naveway Capture.png")
        #expect(try Data(contentsOf: plain.url) == result.png)
    }

    @Test func quickSaveRefusesReplacedDirectoriesAndInvalidInput() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try CaptureSaveFolder(root)
        await #expect(throws: CaptureExport.Failure.self) {
            try await ShareableScreenshot(png: Data([1])).quickSave(in: folder, filenameTemplate: "invalid")
        }
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let png = try CaptureExport.png(fixture(), dpi: nil)
        await #expect(throws: CaptureSaveFolder.Failure.self) {
            try await ShareableScreenshot(png: png).quickSave(in: folder, filenameTemplate: "file")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    private func fixture() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        context.setFillColor(gray: 0, alpha: 1)
        for x in stride(from: 0, to: 120, by: 2) { context.fill(CGRect(x: x, y: 0, width: 1, height: 80)) }
        return try #require(context.makeImage())
    }

    // Single-pixel crop uses top-left image coordinates, just like the editing gesture.
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(ctx.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: data, count: 4))
    }

    @Test func marksFollowImageCoordinatesAndPreserveOriginalDimensions() throws {
        let source = try fixture()
        let step = AnnotationMark(tool: .step, start: CGPoint(x: 0.25, y: 0.25), end: .zero, label: "1")
        let result = try #require(AnnotationDrawing.render(source, marks: [step]))
        #expect(result.width == 120 && result.height == 80)
        let top = try pixel(result, x: 36, y: 20)
        #expect(Int(top[0]) > Int(top[1]) + 80)
        let lower = try pixel(result, x: 36, y: 60)
        #expect(lower == (try pixel(source, x: 36, y: 60)))
    }

    @Test func mosaicBlocksFineDetailsWithinSelectionAndMeasureIsTemporary() throws {
        let source = try fixture()
        let selection = AnnotationMark(tool: .mosaic, start: CGPoint(x: 0.1, y: 0.1),
                                       end: CGPoint(x: 0.6, y: 0.5))
        let ruler = AnnotationMark(tool: .measure, start: .zero, end: CGPoint(x: 1, y: 1))
        let result = try #require(AnnotationDrawing.render(source, marks: [selection, ruler]))
        let first = try pixel(result, x: 30, y: 20), second = try pixel(result, x: 31, y: 20)
        #expect(first == second)
        #expect(first[0] > 10 && first[0] < 245)
        let outside = try pixel(result, x: 31, y: 66)
        #expect(outside == (try pixel(source, x: 31, y: 66)))
    }

    @Test func toolsAcceptHorizontalArrowsAndSingleClicks() {
        let a = CGPoint(x: 0.1, y: 0.2), b = CGPoint(x: 0.9, y: 0.2)
        #expect(AnnotationMark(tool: .arrow, start: a, end: b).isValid)
        #expect(!AnnotationMark(tool: .rectangle, start: a, end: b).isValid)
        #expect(!AnnotationMark(tool: .text, start: a, end: a, label: "  ").isValid)
        #expect(AnnotationMark(tool: .step, start: a, end: a).isValid)
    }

    @Test func measurementsUseOriginalPixelAxesAndAppearInPNGExport() throws {
        let source = try fixture()
        let start = CGPoint(x: 0.1, y: 0.25), end = CGPoint(x: 0.75, y: 0.85)
        let cases: [(AnnotationMeasurement.Mode, AnnotationMeasurement.Shape, String, [CGPoint])] = [
            (.horizontal, .length(CGPoint(x: 12, y: 20), CGPoint(x: 90, y: 20)), "78 px", [CGPoint(x: 50, y: 20)]),
            (.vertical, .length(CGPoint(x: 12, y: 20), CGPoint(x: 12, y: 68)), "48 px", [CGPoint(x: 12, y: 50)]),
            (.area, .area(CGRect(x: 12, y: 20, width: 78, height: 48)), "78 × 48 px · (12, 20)",
             (22..<60).map { CGPoint(x: $0, y: 68) })
        ]
        for (mode, geometry, label, samples) in cases {
            var mark = AnnotationMark(tool: .measure, start: start, end: end, weight: 2)
            mark.style.measurement = mode
            let measurement = try #require(AnnotationMeasurement.resolve(mark, source: source))
            #expect(measurement.shape == geometry && measurement.label == label)
            mark.measurement = measurement
            #expect(mark.isValid && mark.isExportable)

            let rendered = try #require(AnnotationDrawing.render(source, marks: [mark]))
            let png = try CaptureExport.png(rendered, dpi: 144)
            let pixels = try #require(NSBitmapImageRep(data: png)?.cgImage)
            #expect(pixels.width == source.width && pixels.height == source.height)
            #expect(CaptureExport.imageDPI(png) == 144)
            let renderedSamples = try samples.map { try pixel(pixels, x: Int($0.x), y: Int($0.y)) }
            #expect(renderedSamples.contains { Int($0[0]) > Int($0[1]) + 80 })
        }

        var vertical = AnnotationMark(tool: .measure, start: start, end: CGPoint(x: 0.8, y: start.y))
        vertical.style.measurement = .vertical
        #expect(AnnotationMeasurement.resolve(vertical, source: source) == nil)
        #expect(!vertical.isValid)
    }

    @Test func edgeDetectionUsesSourceAxisSpansAndRespectsToleranceAndSearchBounds() throws {
        let source = try colorFixture()
        let anchor = CGPoint(x: 34.5 / 96, y: 16.5 / 64)
        var mark = AnnotationMark(tool: .measure, start: anchor, end: anchor)
        mark.style.measurement = .automatic
        mark.style.edgeTolerance = 0
        #expect(AnnotationMeasurement.resolve(mark, source: source)?.shape == .area(CGRect(x: 20, y: 7, width: 31, height: 37)))
        mark.style.edgeTolerance = 3
        #expect(AnnotationMeasurement.resolve(mark, source: source)?.shape == .area(CGRect(x: 20, y: 7, width: 46, height: 37)))

        var limited = AnnotationMark(tool: .measure, start: CGPoint(x: 60.0 / 96, y: 40.0 / 64),
                                     end: CGPoint(x: 24.0 / 96, y: 12.0 / 64), style: mark.style)
        let measurement = try #require(AnnotationMeasurement.resolve(limited, source: source))
        #expect(measurement.shape == .area(CGRect(x: 24, y: 12, width: 36, height: 28)))
        #expect(measurement.label == "36 × 28 px · (24, 12)")
        limited.measurement = measurement
        let rendered = try #require(AnnotationDrawing.render(source, marks: [limited]))
        let edge = try (26..<58).map { try pixel(rendered, x: $0, y: 40) }
        #expect(edge.contains { Int($0[0]) > Int($0[1]) + 80 })
    }

    @Test func colorSamplesUseUnpremultipliedSRGBAndIgnoreFullyTransparentPixels() throws {
        let source = try colorFixture()
        var mark = AnnotationMark(tool: .measure, start: .zero, end: .zero, weight: 2)
        mark.style.measurement = .color
        let sampled = try #require(AnnotationMeasurement.resolve(mark, source: source))
        #expect(sampled.shape == .color(CGPoint(x: 0.5, y: 0.5), .init(red: 0, green: 128, blue: 255)))
        #expect(sampled.label == "#0080FF")
        mark.measurement = sampled
        #expect(mark.isValid)
        let rendered = try #require(AnnotationDrawing.render(source, marks: [mark]))
        let topEdge = try (2..<18).flatMap { y in try (3..<19).map { try pixel(rendered, x: $0, y: y) } }
        #expect(topEdge.contains { $0[0] < 10 && $0[1] > 110 && $0[1] < 150 && $0[2] > 240 && $0[3] == 255 })

        mark.end = CGPoint(x: 1, y: 1)
        #expect(AnnotationMeasurement.resolve(mark, source: source) == nil)
    }

    @Test func scrollingIncreasesExportedStrokeAndTextWithoutResizingTheImage() throws {
        let source = try fixture()
        let size = CGSize(width: source.width, height: source.height)
        func redPixels(_ mark: AnnotationMark) throws -> Int {
            let result = try #require(AnnotationDrawing.render(source, marks: [mark]))
            #expect(result.width == source.width && result.height == source.height)
            let data = try #require(result.dataProvider?.data)
            let bytes = try #require(CFDataGetBytePtr(data))
            var count = 0
            for row in 0..<result.height {
                for column in 0..<result.width {
                    let i = row * result.bytesPerRow + column * 4
                    if Int(bytes[i]) > Int(bytes[i + 1]) + 80 { count += 1 }
                }
            }
            return count
        }
        for tool in [AnnotationTool.rectangle, .oval, .line, .arrow, .text, .step] {
            var weight: CGFloat = 1
            var style = AnnotationStyle()
            let mark = AnnotationMark(tool: tool, start: CGPoint(x: 0.3, y: 0.3),
                                      end: CGPoint(x: 0.8, y: 0.7), label: "12")
            let target = try #require(AnnotationSizeTarget(tool: tool, style: style))
            var draft: AnnotationMark? = mark
            target.adjust(by: 5, tool: tool, pixels: size, weight: &weight, style: &style, pending: &draft)
            let before = try redPixels(mark)
            let after = try redPixels(#require(draft))
            #expect(before > 0 && after > before, "Expected a larger \(tool.rawValue)")
        }
    }

    @Test func aTextCalloutAddsAnArrowFromTheLabelToTheTarget() throws {
        let source = try fixture()
        let target = CGPoint(x: 0.25, y: 0.25)
        var callout = AnnotationMark(tool: .text, start: target, end: target, label: "A", weight: 2)
        callout.style.textLeader = true
        #expect(!callout.isValid)
        callout.end = CGPoint(x: 0.75, y: 0.75)
        #expect(callout.isValid)
        let rendered = try #require(AnnotationDrawing.render(source, marks: [callout]))
        let leader = try pixel(rendered, x: 60, y: 40)
        #expect(Int(leader[0]) > Int(leader[1]) + 100)
    }

    private func colorFixture() throws -> CGImage {
        let width = 96, height = 64
        var bytes = [UInt8]()
        for y in 0..<height {
            for x in 0..<width {
                if x == 0 && y == 0 { bytes.append(contentsOf: [0, 64, 128, 128]) }
                else if x == width - 1 && y == height - 1 { bytes.append(contentsOf: [0, 0, 0, 0]) }
                else if (20..<66).contains(x), (7..<44).contains(y) {
                    bytes.append(contentsOf: x < 51 ? [66, 150, 206, 255] : [68, 151, 204, 255])
                } else { bytes.append(contentsOf: [26, 36, 46, 255]) }
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let format = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: width * 4, space: space, bitmapInfo: format, provider: provider,
                                   decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
