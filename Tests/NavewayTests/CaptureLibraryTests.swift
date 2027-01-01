import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct CaptureLibraryTests {
    @MainActor @Test func thumbnailsAreBoundedAndDoNotChangeThePixelSizeOfDirectPins() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root)
        let context = try #require(CGContext(data: nil, width: 720, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        let pixels = try #require(context.makeImage())
        for scale in [1, 2] {
            let png = try CaptureExport.png(pixels, dpi: Double(72 * scale))
            let url = try await history.add(png)
            let entry = try #require(try await history.entries().first { $0.url == url })
            let thumbnail = try await history.thumbnail(for: entry)
            #expect(thumbnail.width == 128 && thumbnail.height == 64)
            let image = try await entry.imageForPin(in: history)
            #expect(image.size == CGSize(width: 720 / scale, height: 360 / scale))
            let pin = try PinOCR.pixels(image, region: nil)
            #expect(pin.width == 720 && pin.height == 360)
            #expect(try await history.read(entry) == png)
        }
        #expect(try await history.entries().count == 2)
    }

    @MainActor @Test func staleThumbnailCannotPinAnInPlaceEditWithRestoredTime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root)
        let url = try await history.add(png(dpi: 144))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let entry = try #require(try await history.entries().first)
        _ = try await history.thumbnail(for: entry)
        let replacement = try png(dpi: 72)
        try #require(replacement.count == entry.bytes)
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: replacement)
        try file.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        await #expect(throws: CaptureHistory.Failure.changed) { try await entry.imageForPin(in: history) }
        await #expect(throws: CaptureHistory.Failure.changed) { try await history.thumbnail(for: entry) }
        #expect(try await history.read(url) == replacement)
    }

    @MainActor @Test func anOldThumbnailCannotAuthorizePinningAReplacementOrLinkedCapture() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root)
        let url = try await history.add(png(patterned: true))
        let entry = try #require(try await history.entries().first)
        _ = try await history.thumbnail(for: entry)
        try png(dpi: 72).write(to: url, options: .atomic)
        await #expect(throws: CaptureHistory.Failure.changed) { try await history.thumbnail(for: entry) }
        await #expect(throws: CaptureHistory.Failure.changed) { try await entry.imageForPin(in: history) }
        let replacement = try #require(try await history.entries().first)
        try FileManager.default.linkItem(at: url, to: root.appendingPathComponent("alias"))
        await #expect(throws: CaptureHistory.Failure.changed) { try await replacement.imageForPin(in: history) }
        await #expect(throws: CaptureHistory.Failure.changed) { try await history.thumbnail(for: replacement) }
    }

    @MainActor @Test func unreadableOrOversizedImagesRemainReviewableWithoutOpeningThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root)
        let url = try await history.add(png(patterned: true))
        let limited = CaptureHistory(directory: root, maxBytes: 1)
        let original = try #require(try await limited.entries().first)
        await #expect(throws: CaptureHistory.Failure.tooLarge) { try await limited.thumbnail(for: original) }
        await #expect(throws: CaptureHistory.Failure.tooLarge) { try await original.imageForPin(in: limited) }
        for malformed in [Data(), Data("not an image".utf8)] {
            try malformed.write(to: url, options: .atomic)
            let entry = try #require(try await history.entries().first)
            await #expect(throws: CaptureHistory.Failure.invalidImage) { try await history.thumbnail(for: entry) }
            await #expect(throws: CaptureHistory.Failure.invalidImage) { try await entry.imageForPin(in: history) }
            #expect(try await history.verifiedURL(for: entry) == url)
        }
    }

    @MainActor @Test func leavingTheHistoryListCancelsAQueuedThumbnailAndPin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root)
        try await history.add(png(patterned: true))
        let entry = try #require(try await history.entries().first)
        let task = Task { @MainActor in
            await #expect(throws: CancellationError.self) { try await history.thumbnail(for: entry) }
            await #expect(throws: CancellationError.self) { try await entry.imageForPin(in: history) }
        }
        task.cancel()
        await task.value
    }

    @Test func captureRecoveryPreviewsOnlyTheReviewedImageAndLeavesAnOccupiedTargetAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = root.appendingPathComponent("History")
        let history = CaptureHistory(directory: saved)
        let data = try png(patterned: true)
        let url = try await history.add(data)
        let journal = TrashRecoveryJournal(directory: root.appendingPathComponent("Recovery"), requiresSystemTrash: false)
        let item = try #require(try await history.entries().first)
        let destination = root.appendingPathComponent("moved 2.png")
        let moved = try await history.trash(item, journal: journal) { file in
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }
        let receipt = try #require(moved)
        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        let captures = HistoryRecovery.captures(CaptureHistory(directory: saved))
        #expect(captures.snapshot(in: reopened).receipts.map(\.id) == [receipt.id])
        try Data([3, 2, 1]).write(to: url, options: .withoutOverwriting)
        let thumbnail = try captures.preview(receipt, journal: reopened)
        #expect(thumbnail.id == receipt.id && thumbnail.image.width == 2 * thumbnail.image.height)
        #expect(TrashRecovery.restore([receipt], journal: reopened).restored.isEmpty)
        #expect(try Data(contentsOf: url) == Data([3, 2, 1]))
        #expect(try Data(contentsOf: destination) == data)
        try FileManager.default.removeItem(at: url)
        #expect(TrashRecovery.restore([receipt], journal: reopened).restored == [receipt.id])
        #expect(captures.snapshot(in: reopened).receipts.isEmpty)
        #expect(try await history.read(url) == data)
    }

    private func png(dpi: Int = 144, patterned: Bool = false) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if patterned {
            for row in 0..<10 {
                for column in 0..<20 {
                    let shade = CGFloat((row * 83 + column * 127) % 256) / 255
                    ctx.setFillColor(gray: shade, alpha: 1)
                    ctx.fill(CGRect(x: column * 4, y: row * 4, width: 4, height: 4))
                }
            }
        }
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        let image = try #require(ctx.makeImage())
        let properties: [CFString: Int] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(target, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        return data as Data
    }

    @MainActor @Test func liveScrollCopiesStyledPixelsOnlyIfTheClipboardIsUnchanged() async throws {
        let image = try #require(NSBitmapImageRep(data: png(patterned: true))?.cgImage)
        let raster = LiveScrollImage(image: image, dpi: 144)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pending = LiveScrollOutput.copyPNG(changeCount: board.changeCount)
        let data = try await raster.png(appearance: CaptureAppearance(radius: 6, shadow: true))
        let rendered = try #require(NSBitmapImageRep(data: data)?.cgImage)
        #expect(rendered.width == 116 && rendered.height == 76)
        #expect(CaptureExport.imageDPI(data) == 144)
        board.clearContents()
        #expect(board.setString("Newer copy", forType: .string))
        var otherActions = 0
        let stale = try await pending.perform(data, clipboard: board, chooseDestination: { otherActions += 1; return nil },
                                              afterCapture: { otherActions += 1 })
        #expect(stale != nil && board.string(forType: .string) == "Newer copy")
        let latest = LiveScrollOutput.copyPNG(changeCount: board.changeCount)
        _ = try await latest.perform(data, clipboard: board, chooseDestination: { otherActions += 1; return nil },
                                     afterCapture: { otherActions += 1 })
        #expect(board.data(forType: .png) == data)
        #expect(otherActions == 0)
    }

    @MainActor @Test func liveScrollSaveCanBeCancelledAndRetriedWithTheSamePNG() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try png(patterned: true)
        let save = LiveScrollOutput.savePNG
        var otherActions = 0
        let cancelled = try await save.perform(data, clipboard: board, chooseDestination: { nil },
                                                afterCapture: { otherActions += 1 })
        #expect(cancelled != nil)
        do {
            _ = try await save.perform(data, clipboard: board, chooseDestination: { folder.appendingPathComponent("missing/test.png") },
                                       afterCapture: { otherActions += 1 })
            Issue.record("Saving to a missing folder should fail.")
        } catch is CocoaError {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let destination = folder.appendingPathComponent("Scroll.png")
        let saved = try await save.perform(data, clipboard: board, chooseDestination: { destination },
                                           afterCapture: { otherActions += 1 })
        #expect(saved == .saved("Scroll.png"))
        #expect(try Data(contentsOf: destination) == data)
        #expect(board.changeCount == before && otherActions == 0)
    }

    @MainActor @Test func liveScrollFinishRunsConfiguredStepsOnlyAndCancellationPreventsOutput() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let data = try png()
        var calls = 0
        let note = try await LiveScrollOutput.configured.perform(data, clipboard: board, chooseDestination: {
            Issue.record("Finish should not ask for a destination.")
            return nil
        }, afterCapture: { calls += 1 })
        #expect(note == nil && calls == 1)
        let operation = Task { @MainActor in
            return try await LiveScrollOutput.copyPNG(changeCount: before).perform(data, clipboard: board,
                chooseDestination: { nil }, afterCapture: { calls += 1 })
        }
        operation.cancel()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(board.changeCount == before && calls == 1)
    }

    @MainActor @Test func postCaptureStepsKeepANewerClipboardAndLeaveRecognizedTextAvailable() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let data = try png()
        let clipboard = PostCaptureClipboard(board: board)
        var attempted: [PostCaptureStep] = []
        var displayed = ""
        let outcome = await PostCaptureActions.run(.init(steps: [.copyPNG, .copyOCR, .save])) { step in
            attempted.append(step)
            switch step {
            case .copyPNG: try clipboard.copyPNG(data)
            case .copyOCR:
                try await clipboard.recognizeAndCopy(onRecognized: { displayed = $0 }) {
                    #expect(board.data(forType: .png) == data)
                    await Task.yield()
                    #expect(copyToClipboard("newer", to: board))
                    return "recognized"
                }
            default: Issue.record("A failed step must stop the chain.")
            }
        }
        #expect(outcome.completed == [.copyPNG] && attempted == [.copyPNG, .copyOCR])
        #expect(outcome.status == .failed(.copyOCR, "The clipboard changed. Use Copy Text to copy this result."))
        #expect(displayed == "recognized" && board.string(forType: .string) == "newer")
    }

    @MainActor @Test func postCaptureImageStepsRespectAClipboardChangeBeforeTheStepStarts() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = PostCaptureClipboard(board: board)
        let data = try png()
        #expect(copyToClipboard("newer", to: board))
        let revision = board.changeCount
        #expect(throws: (any Error).self) { try clipboard.copyPNG(data) }
        await #expect(throws: CaptureExport.Failure.clipboardChanged) {
            try await clipboard.copyJPEG(data, options: .init())
        }
        #expect(board.changeCount == revision && board.string(forType: .string) == "newer")
    }

    @MainActor @Test func postCaptureRecognizeKeepsSameOwnerImageEditsAndAdditionalFormats() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = try png(), newer = try png(patterned: true)
        for addFormat in [false, true] {
            let clipboard = PostCaptureClipboard(board: board)
            try clipboard.copyPNG(original)
            let revision = board.changeCount
            var displayed = ""
            let outcome = await PostCaptureActions.run(.init(steps: [.copyOCR])) { _ in
                try await clipboard.recognizeAndCopy(onRecognized: { displayed = $0 }) {
                    if addFormat { try #require(board.setString("Additional text", forType: .string)) }
                    else { try #require(board.setData(newer, forType: .png)) }
                    try #require(board.changeCount == revision)
                    return "Still available"
                }
            }
            #expect(displayed == "Still available")
            #expect(outcome.status == .failed(.copyOCR, "The clipboard changed. Use Copy Text to copy this result."))
            #expect(board.changeCount == revision && board.data(forType: .png) == (addFormat ? original : newer))
            if addFormat { #expect(board.string(forType: .string) == "Additional text") }
        }
    }

    @MainActor @Test func postCaptureImageStepsDoNotReplaceSameOwnerTextOrJPEGEdits() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let data = try png()
        let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        let clipboard = PostCaptureClipboard(board: board)
        try await clipboard.copyJPEG(data, options: .init())
        let first = board.changeCount
        let replacement = try CaptureExport.encode(png(patterned: true), format: .jpeg, resolution: .original)
        try #require(board.setData(replacement, forType: jpeg) && board.changeCount == first)
        #expect(throws: (any Error).self) { try clipboard.copyPNG(data) }
        #expect(board.data(forType: jpeg) == replacement && board.changeCount == first)

        let next = PostCaptureClipboard(board: board)
        try await next.recognizeAndCopy(onRecognized: { _ in }) { "Copied text" }
        let second = board.changeCount
        try #require(board.setString("Updated", forType: .string) && board.changeCount == second)
        await #expect(throws: CaptureExport.Failure.clipboardChanged) {
            try await next.copyJPEG(data, options: .init())
        }
        #expect(board.changeCount == second && board.string(forType: .string) == "Updated")
    }

    @MainActor @Test func postCaptureCanReplaceItsOwnPNGJPEGAndTextInOrder() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = PostCaptureClipboard(board: board)
        let data = try png()
        try clipboard.copyPNG(data)
        #expect(board.data(forType: .png) == data)
        try await clipboard.copyJPEG(data, options: .init())
        #expect(board.data(forType: .init(UTType.jpeg.identifier)) != nil)
        try await clipboard.recognizeAndCopy(onRecognized: { _ in }) { "hello\n你好" }
        #expect(board.string(forType: .string) == "hello\n你好")
        try clipboard.copyPNG(data)
        #expect(board.data(forType: .png) == data)
    }

    @MainActor @Test func postCaptureCancellationAndEmptyOCRDoNotWriteToTheClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(copyToClipboard("original", to: board))
        let revision = board.changeCount
        let clipboard = PostCaptureClipboard(board: board)
        let operation = Task { @MainActor in
            try await clipboard.recognizeAndCopy(onRecognized: { _ in Issue.record("Cancelled text was published.") }) {
                withUnsafeCurrentTask { $0?.cancel() }
                return "too late"
            }
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        await #expect(throws: (any Error).self) {
            try await clipboard.recognizeAndCopy(onRecognized: { _ in }) { " \n " }
        }
        #expect(board.changeCount == revision && board.string(forType: .string) == "original")
    }

    @Test func captureMessagesRelocalizeActionsWithoutInterpretingFileNamesOrErrorDetails() {
        let name = "**Save** %@ 50%.png"
        let result = CaptureActionOutcome(completed: [.copyPNG], status: .failed(.copyOCR, "No text was recognized."))
        let message = CaptureMessage.joined([.combined(7), .previewFailure(name, "Preview [%@]"), .actions(result)])
        let locale = Locale(identifier: "en")
        let english = message.rendered(locale: locale) { $0 }
        let chinese = message.rendered(locale: .init(identifier: "zh-Hans")) {
            ["Combined %lld scroll frames.": "拼接 %lld 帧", "Saved to %@. %@": "已保存 %@。%@",
             "Completed: %@.": "已完成 %@。", "Copy PNG": "复制 PNG", "%@ failed: %@": "%@失败，%@",
             "Recognize and copy text": "识别", "No text was recognized.": "没有文字。"][$0] ?? $0
        }
        #expect(chinese == "拼接 7 帧 已保存 \(name)。Preview [%@] 已完成 复制 PNG。 识别失败，没有文字。")
        #expect(english.contains("Combined 7 scroll frames.") && english.contains(name))
        #expect(english == message.rendered(locale: locale) { $0 })
    }

    @Test func jpegQualityControlsCompressionWithoutChangingDimensions() throws {
        let source = try png(patterned: true)
        let lowQuality = try CaptureExport.encode(source, format: .jpeg, resolution: .original, jpegQuality: 0.1)
        let highQuality = try CaptureExport.encode(source, format: .jpeg, resolution: .original, jpegQuality: 1)
        #expect(lowQuality.count < highQuality.count)
        for jpeg in [lowQuality, highQuality] {
            let encoded = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
            #expect(decoded.width == 80 && decoded.height == 40)
        }
        #expect(CaptureExport.normalizedJPEGQuality(.nan) == 0.9)
        #expect(CaptureExport.normalizedJPEGQuality(-0.2) == 0)
        #expect(CaptureExport.normalizedJPEGQuality(1.2) == 1)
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

    @Test(arguments: [1, 2])
    func screenshotAndAnnotatedPNGPreserveDisplayScale(_ scale: Int) throws {
        let context = try #require(CGContext(data: nil, width: 8_192, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let screenshot = try CaptureExport.png(#require(context.makeImage()), dpi: Double(scale * 72))
        let dpi = try #require(CaptureExport.imageDPI(screenshot))
        #expect(dpi == Double(scale * 72))

        let raw = try #require(NSBitmapImageRep(data: screenshot)?.cgImage)
        let mark = AnnotationMark(tool: .rectangle, start: CGPoint(x: 0.05, y: 0.1),
                                  end: CGPoint(x: 0.1, y: 0.5))
        let marked = try #require(AnnotationDrawing.render(raw, marks: [mark]))
        let annotated = try CaptureExport.png(marked, dpi: dpi)
        let jpeg = try CaptureExport.encode(annotated, format: .jpeg, resolution: .points)
        let decoded = try #require(NSBitmapImageRep(data: jpeg))
        #expect(decoded.pixelsWide == 8_192 / scale)
        #expect(decoded.pixelsHigh == 32 / scale)
    }

    @Test(arguments: [72, 144, 288])
    func originalJPEGKeepsScreenshotResolution(_ dpi: Int) throws {
        let data = try CaptureExport.encode(png(dpi: dpi), format: .jpeg, resolution: .original)
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(CaptureExport.imageDPI(data) == Double(dpi))
        #expect(rep.pixelsWide == 80 && rep.pixelsHigh == 40)
        #expect(rep.size == NSSize(width: 80 * 72 / dpi, height: 40 * 72 / dpi))
    }

    @MainActor @Test func retinaJPEGCanBePastedAtItsOriginalPointSize() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let screenshot = try png(patterned: true)
        for resolution in CaptureResolution.allCases {
            _ = try await CaptureExport.copyJPEG(options: .init(resolution: resolution), to: board) { screenshot }
            let image = try #require(NSImage(pasteboard: board))
            #expect(image.size == NSSize(width: 40, height: 20))
            let rep = try #require(image.representations.first)
            #expect(rep.pixelsWide == (resolution == .original ? 80 : 40))
            #expect(rep.pixelsHigh == (resolution == .original ? 40 : 20))
        }
    }

    @Test func originalJPEGWithNoResolutionStillExportsAtPixelSize() throws {
        let raster = try #require(NSBitmapImageRep(data: png())?.cgImage)
        let source = try CaptureExport.png(raster, dpi: nil)
        #expect(CaptureExport.imageDPI(source) == nil)
        let data = try CaptureExport.encode(source, format: .jpeg, resolution: .original)
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == 80 && rep.pixelsHigh == 40)
        #expect(rep.size == NSSize(width: 80, height: 40))
        #expect(throws: CaptureExport.Failure.missingDPI) {
            try CaptureExport.encode(source, format: .jpeg, resolution: .points)
        }
    }

    @MainActor @Test func clipboardProvidesJPEGAtSelectedPixelSizeAndQuality() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = try png(dpi: 288, patterned: true)
        let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)

        for (mode, width, height) in [(CaptureResolution.original, 80, 40), (.points, 20, 10), (.half, 40, 20)] {
            let options = CaptureJPEGOptions(resolution: mode, quality: 0.15)
            var copiedSource: Data?
            let count = try await CaptureExport.copyJPEG(options: options, to: board, onCopied: { copiedSource = $0 }) { original }
            #expect(copiedSource == original)
            let bytes = try #require(board.data(forType: jpeg))
            #expect(count == bytes.count)
            #expect(board.pasteboardItems?.count == 1)
            // AppKit may also expose legacy image flavors on the pasteboard.
            #expect(board.pasteboardItems?.first?.data(forType: jpeg) == bytes)
            #expect(NSImage(pasteboard: board) != nil)
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            #expect(CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString)
            let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(decoded.width == width && decoded.height == height)
        }
        let originalSize = CaptureJPEGOptions(quality: 1)
        let high = try await CaptureExport.copyJPEG(options: originalSize, to: board) { original }
        let low = try await CaptureExport.copyJPEG(options: .init(quality: 0.15), to: board) { original }
        #expect(low < high)
    }

    @MainActor @Test func invalidCancelledOrStaleCopyKeepsClipboardContents() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try png()
        try #require(board.setString("existing", forType: .string))
        var publicationCount = 0
        let onCopied: (Data) -> Void = { _ in publicationCount += 1 }

        await #expect(throws: CaptureExport.Failure.unreadable) {
            try await CaptureExport.copyJPEG(options: .init(), to: board, onCopied: onCopied) { Data() }
        }
        #expect(board.string(forType: .string) == "existing")

        let cancelled = Task {
            try await CaptureExport.copyJPEG(options: .init(), to: board, onCopied: onCopied) {
                withUnsafeCurrentTask { $0?.cancel() }
                return image
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(board.string(forType: .string) == "existing")

        await #expect(throws: CaptureExport.Failure.clipboardChanged) {
            try await CaptureExport.copyJPEG(options: .init(), to: board, onCopied: onCopied) {
                board.clearContents()
                try #require(board.setString("newer", forType: .string))
                return image
            }
        }
        #expect(board.string(forType: .string) == "newer")
        #expect(publicationCount == 0)
    }

    @MainActor @Test func draggingAPreviewAdvertisesAFilePromiseAndOriginalPNG() throws {
        let original = try png(dpi: 288, patterned: true)
        let provider = try #require(CapturePNGDragProvider(png: original, filenameTemplate: "Reviewed Screenshot",
                                                           onFileWritten: { _ in }, onFailure: { _ in }))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.writeObjects([provider]))

        let receivers = try #require(board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver])
        #expect(receivers.count == 1 && receivers.first?.fileTypes == [UTType.png.identifier])
        let bytes = try #require(board.data(forType: .png))
        #expect(bytes == original && CaptureExport.imageDPI(bytes) == 288)
        #expect(provider.delegate?.filePromiseProvider(provider, fileNameForType: provider.fileType) == "Reviewed Screenshot.png")
    }

    @MainActor @Test func aScreenshotFilePromiseWritesOnlyTheRequestedFileAndPreservesExistingData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try png(patterned: true)
        let provider = try #require(CapturePNGDragProvider(png: original, filenameTemplate: "../Invalid",
                                                           onFileWritten: { _ in }, onFailure: { _ in }))
        let delegate = try #require(provider.delegate)
        #expect(delegate.filePromiseProvider(provider, fileNameForType: provider.fileType) == "Naveway Screenshot.png")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

        let destination = directory.appendingPathComponent("Recipient Name.png")
        var completions: [NSError?] = []
        delegate.filePromiseProvider(provider, writePromiseTo: destination) { completions.append($0 as NSError?) }
        #expect(completions.count == 1 && completions.first == .some(nil))
        #expect(try Data(contentsOf: destination) == original)

        let existing = Data("Recipient already has a file".utf8)
        try existing.write(to: destination)
        delegate.filePromiseProvider(provider, writePromiseTo: destination) { completions.append($0 as NSError?) }
        #expect(completions.count == 2 && completions.last.flatMap { $0 }?.code == Int(EEXIST))
        #expect(try Data(contentsOf: destination) == existing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [destination.lastPathComponent])
    }

    private func exportDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Naveway-Export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @MainActor @Test func manualExportsDoNotClaimANameTakenWhileRendering() async throws {
        let root = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try png(patterned: true)
        let other = Data("Created after Save".utf8)
        for format in CaptureFormat.allCases {
            let url = root.appendingPathComponent("手动导出.\(format.filenameExtension)")
            let selected = try CaptureExport.Destination(url)
            try other.write(to: url)
            var recorded = false
            await #expect(throws: CaptureExport.Failure.destinationChanged) {
                try await CaptureExport.save(original, to: selected, format: format, resolution: .half,
                                             jpegQuality: 0.8, onSaved: { _ in recorded = true })
            }
            #expect(!recorded)
            #expect(try Data(contentsOf: url) == other)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @MainActor @Test func confirmedReplacementRejectsEditsSubstitutionAndRemoval() async throws {
        let root = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try png(patterned: true)
        let later = Data("later".utf8)
        for change in ["edited", "replaced", "removed"] {
            let url = root.appendingPathComponent(change + ".png")
            try Data("first".utf8).write(to: url)
            let selected = try CaptureExport.Destination(url)
            switch change {
            case "edited":
                let handle = try FileHandle(forWritingTo: url)
                try handle.write(contentsOf: later)
                try handle.close()
            case "replaced": try later.write(to: url, options: .atomic)
            default: try FileManager.default.removeItem(at: url)
            }
            await #expect(throws: CaptureExport.Failure.destinationChanged) {
                try await CaptureExport.save(source, to: selected, format: .png, resolution: .original, jpegQuality: 1)
            }
            if change == "removed" {
                #expect(!FileManager.default.fileExists(atPath: url.path))
            } else {
                #expect(try Data(contentsOf: url) == later)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @MainActor @Test func manualSaveCannotBeRedirectedToAReplacementFolderOrLink() async throws {
        let manager = FileManager.default
        let root = try exportDirectory()
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("Selected", isDirectory: true)
        let archived = root.appendingPathComponent("Moved", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent("Draft.png")
        let selected = try CaptureExport.Destination(url)
        let data = try png()
        try manager.moveItem(at: folder, to: archived)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        await #expect(throws: CaptureExport.Failure.destinationChanged) {
            try await CaptureExport.save(data, to: selected, format: .png, resolution: .original, jpegQuality: 1)
        }
        for directory in [folder, archived] {
            #expect(try manager.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
        let regular = root.appendingPathComponent("Other.png")
        let later = Data("untouched".utf8)
        try later.write(to: regular)
        let another = try CaptureExport.Destination(url)
        try manager.createSymbolicLink(at: url, withDestinationURL: regular)
        await #expect(throws: CaptureExport.Failure.destinationChanged) {
            try await CaptureExport.save(data, to: another, format: .png, resolution: .original, jpegQuality: 1)
        }
        #expect(throws: CaptureExport.Failure.destinationChanged) { try CaptureExport.Destination(url) }
        #expect(try manager.destinationOfSymbolicLink(atPath: url.path) == regular.path)
        #expect(try Data(contentsOf: regular) == later)
    }

    @MainActor @Test(arguments: [false, true])
    func movingASelectedFolderBeforePublicationCannotLeaveAScreenshotOrRecordingBehind(pngExport: Bool) throws {
        let manager = FileManager.default
        let root = try exportDirectory()
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("Selected", isDirectory: true)
        let archived = root.appendingPathComponent("Moved", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        func moveFolder() throws {
            try manager.moveItem(at: folder, to: archived)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        if pngExport {
            let data = try png()
            #expect(throws: CaptureExport.Failure.destinationChanged) {
                try CaptureExport.writeNewPNG(data, in: folder, named: "Preview.png") { _ in try moveFolder() }
            }
        } else {
            let selected = try CaptureExport.Destination(folder.appendingPathComponent("Draft.mov"))
            #expect(throws: CaptureExport.Failure.destinationChanged) {
                try selected.write(validateSource: moveFolder) { try $0.write(contentsOf: Data("draft".utf8)) }
            }
        }
        for directory in [folder, archived] {
            #expect(try manager.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    @MainActor @Test func choosingTheDestinationAgainCanReplaceItsUnchangedFile() async throws {
        let root = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Résumé 选择.jpg")
        let source = try png(patterned: true)
        let first = try CaptureExport.Destination(url)
        try Data([1, 2]).write(to: url)
        await #expect(throws: CaptureExport.Failure.destinationChanged) {
            try await CaptureExport.save(source, to: first, format: .jpeg, resolution: .half, jpegQuality: 0.7)
        }
        let reselected = try CaptureExport.Destination(url)
        var history = [Data]()
        try await CaptureExport.save(source, to: reselected, format: .jpeg, resolution: .half, jpegQuality: 0.7,
                                     onSaved: { history.append($0) })
        let saved = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        #expect(saved.pixelsWide == 40 && saved.pixelsHigh == 20)
        #expect(history == [source])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [url.lastPathComponent])
    }

    @MainActor @Test func concurrentManualExportsCommitOnlyOnceForNewAndExistingFiles() async throws {
        let root = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Simultaneous.png")
        let inputs = try [png(), png(patterned: true)]
        // The first batch creates the file. The second batch confirms replacement of that version.
        for _ in 0..<2 {
            let choices = try (0..<8).map { _ in try CaptureExport.Destination(url) }
            var history = [Data]()
            let tasks = choices.enumerated().map { index, choice in
                let bytes = inputs[index % inputs.count]
                return Task { @MainActor in
                    try await CaptureExport.save(bytes, to: choice, format: .png, resolution: .original,
                                                 jpegQuality: 1, onSaved: { history.append($0) })
                }
            }
            var conflicts = 0
            for task in tasks {
                do { try await task.value }
                catch CaptureExport.Failure.destinationChanged { conflicts += 1 }
            }
            #expect(conflicts == choices.count - 1)
            #expect(try history == [Data(contentsOf: url)])
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [url.lastPathComponent])
        }
    }

    @MainActor @Test func cancelledAndUnreadableExportsLeaveTheChosenFileAlone() async throws {
        let root = try exportDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Previous.png")
        let previous = Data("previous".utf8)
        try previous.write(to: url)
        let selected = try CaptureExport.Destination(url)
        let source = try png(patterned: true)
        var recorded = false
        let job = Task { @MainActor in
            try await CaptureExport.save(source, to: selected, format: .png, resolution: .original, jpegQuality: 1,
                                         onSaved: { _ in recorded = true })
        }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        await #expect(throws: CaptureExport.Failure.unreadable) {
            try await CaptureExport.save(Data([0]), to: selected, format: .png, resolution: .original, jpegQuality: 1,
                                         onSaved: { _ in recorded = true })
        }
        #expect(!recorded)
        #expect(try Data(contentsOf: url) == previous)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [url.lastPathComponent])
    }

    @MainActor @Test func successfulSaveRemembersTheFullEditedImageAndLeavesTheOriginalAvailable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory.appendingPathComponent("History", isDirectory: true))
        let original = try png(patterned: true)
        let source = try #require(NSBitmapImageRep(data: original)?.cgImage)
        let mark = AnnotationMark(tool: .rectangle, start: CGPoint(x: 0.1, y: 0.1), end: CGPoint(x: 0.8, y: 0.6))
        let edited = try CaptureExport.png(#require(AnnotationDrawing.render(source, marks: [mark])), dpi: 144)
        let first = try await history.remember(original)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: first.path)

        var committed: Data?
        let onSaved: (Data) -> Void = { committed = $0 }
        let invalid = directory.appendingPathComponent("Missing/Image.jpg")
        await #expect(throws: (any Error).self) {
            try await CaptureExport.save(edited, to: invalid, format: .jpeg, resolution: .half, jpegQuality: 0.5, onSaved: onSaved)
        }
        #expect(committed == nil)

        let output = directory.appendingPathComponent("Edited.jpg")
        try await CaptureExport.save(edited, to: output, format: .jpeg, resolution: .half, jpegQuality: 0.5, onSaved: onSaved)
        let saved = try #require(committed)
        let exported = try #require(NSBitmapImageRep(data: Data(contentsOf: output)))
        #expect(exported.pixelsWide == 40 && exported.pixelsHigh == 20)
        #expect(saved == edited && saved != original)

        let latest = try await history.remember(saved)
        #expect(try await history.remember(saved) == latest)
        #expect(try await history.remember(original, matching: first) == first)
        #expect(try await history.entries().map(\.url) == [latest, first])
        #expect(try await history.read(latest) == edited)
        #expect(try await history.read(first) == original)
    }

    @Test func captureRecallTraversesHistoryAndReturnsToTheCurrentPreview() {
        let older = URL(fileURLWithPath: "/History/older.png")
        let newer = URL(fileURLWithPath: "/History/newer.png")
        let removed = URL(fileURLWithPath: "/History/removed.png")
        let entries = [newer, older]
        let start = CaptureHistoryNavigation(newestFirst: entries, current: nil, recalled: nil)
        #expect(start.destination(.older) == .saved(newer))
        #expect(start.destination(.newer) == nil)
        let latest = CaptureHistoryNavigation(newestFirst: entries, current: nil, recalled: newer)
        #expect(latest.destination(.older) == .saved(older))
        #expect(latest.destination(.newer) == .current)
        let archived = CaptureHistoryNavigation(newestFirst: entries, current: newer, recalled: older)
        #expect(archived.destination(.older) == nil)
        #expect(archived.destination(.newer) == .current)
        let stale = CaptureHistoryNavigation(newestFirst: entries, current: nil, recalled: removed)
        #expect(stale.destination(.newer) == .current)
    }

    @Test func newerWindowSetCapturesStopAtTheNewestEntryWithoutLoopingThroughThePreview() {
        let entries = (0..<4).map { URL(fileURLWithPath: "/History/\($0).png") }
        for index in entries.indices {
            let preview = entries[index]
            for i in entries.indices {
                let navigation = CaptureHistoryNavigation(newestFirst: entries, current: preview,
                                                          recalled: i == index ? nil : entries[i])
                func expected(_ j: Int) -> CaptureHistoryNavigation.Destination? {
                    guard entries.indices.contains(j) else { return nil }
                    return j == index ? .current : .saved(entries[j])
                }
                #expect(navigation.destination(.newer) == expected(i - 1))
                #expect(navigation.destination(.older) == expected(i + 1))
            }
        }
    }

    @Test func captureRecallStillReturnsToThePreviewWhenItsEntryOrTheRecalledFileIsGone() {
        let entries = (0..<2).map { URL(fileURLWithPath: "/History/\($0).png") }
        let removed = URL(fileURLWithPath: "/History/expired.png")
        let expiredPreview = CaptureHistoryNavigation(newestFirst: entries, current: removed, recalled: entries[0])
        #expect(expiredPreview.destination(.newer) == .current)
        let expiredRecall = CaptureHistoryNavigation(newestFirst: entries, current: entries[1], recalled: removed)
        #expect(expiredRecall.destination(.newer) == .current)
        let empty = CaptureHistoryNavigation(newestFirst: [], current: entries[1], recalled: removed)
        #expect(empty.destination(.older) == nil)
        #expect(empty.destination(.newer) == .current)
    }

    @Test func captureRecallKeysLeaveTextInputAndModifiedKeysAlone() {
        #expect(CaptureHistoryDirection(characters: ",", modifiers: [], editingText: false) == .older)
        #expect(CaptureHistoryDirection(characters: ".", modifiers: .capsLock, editingText: false) == .newer)
        #expect(CaptureHistoryDirection(characters: ".", modifiers: [], editingText: true) == nil)
        #expect(CaptureHistoryDirection(characters: ".", modifiers: .command, editingText: false) == nil)
        #expect(CaptureHistoryDirection(characters: "a", modifiers: [], editingText: false) == nil)
    }

    @Test func customCaptureLimitPreservesOlderImagesAndReusesReviewedOutputAtCapacity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root, maxEntries: 1)
        let a = try png(), b = try png(patterned: true)
        #expect(CaptureHistory.customLimit(0) == nil)
        #expect(CaptureHistory.customLimit(-1) == 30 && CaptureHistory.customLimit(101) == 30)
        #expect(CaptureHistory.customLimit(100) == 100)
        let first = try await history.remember(a, pauseAtCount: 1)
        await #expect(throws: CaptureHistory.Failure.full) { try await history.remember(b, pauseAtCount: 1) }
        let next = try await history.remember(b, pauseAtCount: 2)
        #expect(try await history.remember(a, matching: first, pauseAtCount: 1) == first)
        await #expect(throws: CaptureHistory.Failure.full) { try await history.add(a, pauseAtCount: 1) }
        await #expect(throws: CaptureHistory.Failure.full) { try await history.add(a) }
        #expect(try await history.read(first) == a)
        #expect(try await history.read(next) == b)
        #expect(try await history.entries().count == 2)
    }

    @Test func anInterruptedPNGDoesNotEvictTheLastCompleteCapture() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CaptureHistory(directory: root, maxEntries: 1)
        let data = try png(patterned: true)
        let original = try await history.add(data)
        let interrupted = data.prefix(data.count / 2)
        await #expect(throws: CaptureHistory.Failure.invalidImage) { try await history.remember(interrupted) }
        #expect(try await history.entries().map(\.url) == [original])
        #expect(try await history.read(original) == data)
    }

    @MainActor @Test func anInterruptedPNGDoesNotReplaceTheClipboardOrReachAnExportOrReceiver() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("before", forType: .string))
        let revision = board.changeCount
        let original = try png(patterned: true)
        for missing in [1, 12, original.count / 2] {
            let data = original.dropLast(missing)
            #expect(!CaptureAutomationPayload.validatePNG(data))
            #expect(!CaptureExport.copyPNG(data, to: board))
            #expect(throws: CaptureExport.Failure.unreadable) {
                try CaptureExport.writeNewPNG(data, in: root, named: "partial-\(missing).png")
            }
            for format in CaptureFormat.allCases {
                #expect(throws: CaptureExport.Failure.unreadable) {
                    try CaptureExport.encode(data, format: format, resolution: .original)
                }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(board.changeCount == revision && board.string(forType: .string) == "before")
        let slice = (Data([0]) + original).dropFirst()
        #expect(CaptureAutomationPayload.validatePNG(slice))
        #expect(CaptureExport.copyPNG(slice, to: board))
        #expect(board.data(forType: .png) == original)
    }

    @MainActor @Test func intactEndsCannotHideMissingOrCorruptPNGChunks() async throws {
        let bytes = try png(patterned: true)
        let idat = try #require(bytes.range(of: Data("IDAT".utf8)))
        var changed = bytes
        changed[idat.upperBound + 2] ^= 1
        var shortened = bytes
        shortened.remove(at: idat.upperBound)
        var oversized = bytes
        oversized[idat.lowerBound - 4] = 0xff
        var earlyEnd = bytes
        earlyEnd.insert(contentsOf: bytes.suffix(12), at: idat.lowerBound - 4)
        var repeatedHeader = bytes
        repeatedHeader.insert(contentsOf: bytes[8..<33], at: 33)
        let noData = bytes.prefix(33) + bytes.suffix(12)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(CaptureExport.copyPNG(bytes, to: board))
        let revision = board.changeCount
        for broken in [changed, shortened, oversized, earlyEnd, repeatedHeader, noData] {
            #expect(!CaptureExport.copyPNG(broken, to: board))
            #expect(!CaptureAutomationPayload.validatePNG(broken))
            #expect(throws: CaptureHistory.Failure.invalidImage) { try CaptureHistory.imageSource(broken) }
            #expect(throws: CaptureExport.Failure.unreadable) {
                try CaptureExport.encode(broken, format: .png, resolution: .original)
            }
            await #expect(throws: CaptureExport.Failure.unreadable) {
                try await ShareableScreenshot(png: broken).renderPNG()
            }
            let drag = CapturePNGDragProvider(png: broken, filenameTemplate: "", onFileWritten: { _ in }, onFailure: { _ in })
            #expect(drag == nil)
        }
        #expect(board.changeCount == revision && board.data(forType: .png) == bytes)
    }

    @Test func emptyPNGDataChunksAreAllowedOnlyInAContinuousImageStream() throws {
        let bytes = try png(patterned: true)
        let offset = try #require(bytes.range(of: Data("IDAT".utf8))).lowerBound - 4
        // Empty IDAT and an ancillary chunk, both with valid checksums.
        let empty = Data([0, 0, 0, 0, 73, 68, 65, 84, 0x35, 0xaf, 0x06, 0x1e])
        let extra = Data([0, 0, 0, 0, 122, 90, 90, 122, 0xb4, 0x69, 0x19, 0x7e])
        let before = bytes.prefix(offset), after = bytes.suffix(from: offset)
        let valid = before + extra + empty + after
        #expect(CaptureExport.hasValidPNGChunks(valid))
        #expect(CaptureExport.hasValidPNGChunks((Data([0]) + valid).dropFirst()))
        #expect(!CaptureExport.hasValidPNGChunks(before + empty + extra + after))
        #expect(!CaptureExport.hasValidPNGChunks(before + empty + bytes.suffix(12)))
    }

    @Test func pausingAtTheByteLimitLeavesExistingPNGsIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try png()
        let history = CaptureHistory(directory: root, maxBytes: data.count * 2)
        let a = try await history.add(data, pauseAtCount: 3)
        let b = try await history.add(data, pauseAtCount: 3)
        await #expect(throws: CaptureHistory.Failure.full) { try await history.add(data, pauseAtCount: 3) }
        #expect(try await history.read(a) == data)
        #expect(try await history.read(b) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @MainActor @Test func windowSetReportsFullHistoryWithoutLosingExports() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "WindowLimit-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let history = CaptureHistory(directory: root.appendingPathComponent("History"))
        let windows = (1...2).map { WindowSetWindow(id: UInt32($0), processID: 1, label: "Fixture \($0)") }
        let image = try #require(NSBitmapImageRep(data: png(patterned: true))?.cgImage)
        defaults.set(true, forKey: CaptureHistory.preferenceKey)
        defaults.set(1, forKey: CaptureHistory.limitKey)
        let result = try await WindowSetCapture.save(windows, parent: root, defaults: defaults, history: history) { window, _ in
            (image, Double(window.id))
        }
        #expect(result.saved == 2 && result.unsaved.isEmpty && result.failures.count == 1)
        let failure = try #require(result.failures.first)
        #expect(failure.kind == .history && failure.window == "Fixture 2")
        #expect(failure.reason == "The PNG was saved, but capture history is full.")
        let entries = try await history.entries()
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(try await history.read(entry) == Data(contentsOf: result.files[0].url))
        #expect(try CaptureExport.imageDPI(Data(contentsOf: result.files[1].url)) == 144)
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

    @Test func historyRejectsExistingFolderLinksAndSkipsHardLinkedCapturesDuringRollover() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let other = root.appendingPathComponent("Other")
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        let original = try png()
        let unrelated = other.appendingPathComponent(UUID().uuidString + ".png")
        try original.write(to: unrelated)
        let linked = root.appendingPathComponent("Linked")
        try files.createSymbolicLink(at: linked, withDestinationURL: other)
        for directory in [linked, linked.appendingPathComponent("Missing")] {
            let history = CaptureHistory(directory: directory, maxEntries: 1)
            await #expect(throws: CaptureHistory.Failure.unavailable) { try await history.entries() }
            await #expect(throws: CaptureHistory.Failure.unavailable) { try await history.add(original) }
        }
        #expect(try files.contentsOfDirectory(atPath: other.path) == [unrelated.lastPathComponent])

        let directory = root.appendingPathComponent("History")
        let history = CaptureHistory(directory: directory, maxEntries: 1)
        let first = try await history.add(original)
        let selected = try #require(await history.entries().first)
        let alias = other.appendingPathComponent("Linked File.png")
        try files.linkItem(at: first, to: alias)
        await #expect(throws: CaptureHistory.Failure.changed) { try await history.verifiedURL(for: selected) }
        let latest = try await history.add(png(patterned: true))
        #expect(try await history.entries().map(\.url) == [latest])
        for url in [first, alias, unrelated] { #expect(try Data(contentsOf: url) == original) }
    }

    @MainActor @Test func windowSetKeepsSuccessfulExportsWithTheirOriginalScaleAndPartialFailure() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let suite = "WindowSet-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let directory = root.appendingPathComponent("History")
        let history = CaptureHistory(directory: directory)
        let windows = (1...3).map { WindowSetWindow(id: UInt32($0), processID: 1, label: "Fixture \($0)") }
        let image = try #require(NSBitmapImageRep(data: png(patterned: true))?.cgImage)
        defaults.set(true, forKey: CaptureHistory.preferenceKey)
        let result = try await WindowSetCapture.save(windows, parent: root, defaults: defaults, history: history) { window, budget in
            if window.id == 2 { throw WindowSetCaptureError.unavailable }
            #expect(budget.pixelsUsed == (window.id == 1 ? 0 : 3200))
            return (image, window.id == 1 ? 1 : 2)
        }
        #expect(result.selected == 3 && result.saved == 2 && !result.cancelled)
        #expect(result.failures.first?.kind == .export)
        #expect(result.failures.map(\.window) == ["Fixture 2"])
        #expect(result.files.map(\.window.label) == ["Fixture 1", "Fixture 3"])
        #expect(result.files.map(\.url.lastPathComponent) == ["Window 01.png", "Window 02.png"])
        #expect(result.unsaved.map(\.label) == ["Fixture 2"])
        let folder = try #require(result.folder)
        let restarted = CaptureHistory(directory: directory)
        let entries = try await restarted.entries()
        #expect(entries.count == 2)
        var recalled: [Data] = []
        for entry in entries { recalled.append(try await restarted.read(entry)) }
        for (index, scale) in [1, 2].enumerated() {
            let data = try Data(contentsOf: folder.appendingPathComponent("Window 0\(index + 1).png"))
            #expect(CaptureExport.imageDPI(data) == Double(scale * 72))
            #expect(recalled.contains(data))
            let points = try CaptureExport.encode(data, format: .png, resolution: .points)
            let decoded = try #require(NSBitmapImageRep(data: points))
            #expect(decoded.pixelsWide == 80 / scale && decoded.pixelsHigh == 40 / scale)
        }
    }

    @MainActor @Test func windowSetHonorsOptOutAndSeparatesExportFromHistoryErrors() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let suite = "WindowSet-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let history = CaptureHistory(directory: root.appendingPathComponent("History"), maxBytes: 1)
        let window = WindowSetWindow(id: 1, processID: 1, label: "Fixture")
        let image = try #require(NSBitmapImageRep(data: png())?.cgImage)
        for enabled in [false, true] {
            defaults.set(enabled, forKey: CaptureHistory.preferenceKey)
            let result = try await WindowSetCapture.save([window], parent: root, defaults: defaults, history: history) { _, _ in
                (image, 2)
            }
            #expect(result.selected == 1 && result.saved == 1 && !result.cancelled)
            #expect(result.failures.count == (enabled ? 1 : 0))
            #expect(result.unsaved.isEmpty && result.files.count == 1)
            if enabled { #expect(result.failures.first?.kind == .history) }
            let folder = try #require(result.folder)
            #expect(try files.contentsOfDirectory(atPath: folder.path) == ["Window 01.png"])
        }
        let result = try await WindowSetCapture.save([window], parent: root, defaults: defaults, history: history) { _, _ in
            defaults.set(false, forKey: CaptureHistory.preferenceKey)
            return (image, 1)
        }
        #expect(result.saved == 1 && result.failures.isEmpty)
        #expect(try await history.entries().isEmpty)
    }

    @Test func historyRejectsAReplacedSelectionAndRestoresAnExplicitlyReviewedCapture() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory.appendingPathComponent("History"))
        let journal = TrashRecoveryJournal(directory: directory.appendingPathComponent("Recovery"), requiresSystemTrash: false)
        let trash = directory.appendingPathComponent("Trashed.png")
        let original = try png()
        let replacement = try png(patterned: true)
        let url = try await history.add(original)
        let selected = try #require(await history.entries().first)
        #expect(try await history.read(selected) == original)

        try replacement.write(to: url, options: .atomic)
        await #expect(throws: CaptureHistory.Failure.changed) { try await history.read(selected) }
        await #expect(throws: CaptureHistory.Failure.changed) {
            try await history.trash(selected, journal: journal) { _ in
                Issue.record("A stale history selection reached Trash.")
                return nil
            }
        }
        #expect(try Data(contentsOf: url) == replacement)

        let reviewed = try #require(await history.entries().first)
        #expect(try await history.read(reviewed) == replacement)
        let moved = try await history.trash(reviewed, journal: journal) { original in
            try FileManager.default.moveItem(at: original, to: trash)
            return trash
        }
        let receipt = try #require(moved)
        #expect(try await history.entries().isEmpty)
        #expect(try Data(contentsOf: trash) == replacement)

        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        #expect(reopened.snapshot().receipts.map(\.id) == [receipt.id])
        #expect(TrashRecovery.restore([receipt], journal: reopened).restored == [receipt.id])
        #expect(reopened.snapshot().receipts.isEmpty)
        #expect(try await history.read(url) == replacement)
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
