import AppKit
import Combine
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct PinGIFTests {
    @Test @MainActor func menuOCRSkipsPlayingGIFsAndReleasesAPausedFramesTextOnResume() async throws {
        let domain = "Naveway.MenuGIF.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        let animation = try #require(PinGIF(data: gif(loopCount: 0)))
        let cover = NSImage(cgImage: animation.firstFrame.pixels, size: .zero)
        let pin = FloatingPin(media: .image(cover, animation: animation), title: "Pin", defaults: defaults) { _ in "Frame" }
        pin.setGIFPlaying(true)
        #expect(pin.prepareMenuText() == nil && pin.playsGIF)
        pin.setGIFPlaying(false)
        let job = try #require(pin.prepareMenuText())
        await job.value
        #expect(pin.canCopyMenuText && pin.recognizedText == "Frame")
        pin.setGIFPlaying(true)
        #expect(pin.playsGIF && !pin.canCopyMenuText && pin.recognizedText.isEmpty)
    }

    @Test @MainActor func fileAndClipboardKeepGIFFramesAndTiming() async throws {
        let data = try gif(loopCount: 2)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("pin.gif")
        try data.write(to: file)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier)))
        let clipboard = try PinLibrary.readClipboardMedia(board)
        for media in [try PinLibrary.readFile(file), clipboard.media] {
            guard case let .image(cover, animation?) = media else {
                Issue.record("An animated GIF was flattened on import")
                continue
            }
            #expect(cover.size == CGSize(width: 32, height: 16))
            #expect(animation.data == data && animation.frameCount == 2 && animation.loopCount == 2)
            let decoded = await animation.decoder.frame(at: 1)
            let next = try #require(decoded)
            #expect(abs(animation.firstFrame.delay - 0.04) < 0.005)
            #expect(abs(next.delay - 0.12) < 0.005)
            #expect(try grayscale(animation.firstFrame.pixels) < 0.05)
            #expect(try grayscale(next.pixels) > 0.95)
        }

        try gif(loopCount: 1, frames: 1).write(to: file)
        guard case .image(_, nil) = try PinLibrary.readFile(file) else { Issue.record("A single-frame GIF started playback"); return }
    }

    @Test @MainActor func pausingAndHidingRetainTheCurrentFrameAndStopUpdates() async throws {
        _ = NSApplication.shared
        let data = try gif(loopCount: 0)
        let animation = try #require(PinGIF(data: data))
        let cover = NSImage(cgImage: animation.firstFrame.pixels, size: .zero)
        let pin = FloatingPin(media: .image(cover, animation: animation), title: "GIF fixture")
        #expect(pin.playsGIF == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let panel = OffscreenPanel(contentRect: CGRect(x: 0, y: 0, width: 200, height: 160),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = pin
        pin.window = panel
        defer { panel.close() }

        var updates = 0
        pin.onGIFFrame = { updates += 1 }
        pin.setGIFPlaying(false)
        pin.setGIFPlaying(true)
        await waitForFrame { updates > 0 }
        try #require(updates > 0)

        pin.setVisible(false)
        let hiddenUpdates = updates
        let hiddenFrame = try #require(pin.gifFrameImage)
        try await Task.sleep(for: .milliseconds(180))
        #expect(updates == hiddenUpdates && pin.gifFrameImage === hiddenFrame)
        #expect(pin.playsGIF)

        pin.setVisible(true)
        await waitForFrame { updates > hiddenUpdates }
        try #require(updates > hiddenUpdates)
        pin.setGIFPlaying(false)
        let paused = try #require(pin.gifFrameImage)
        let pausedUpdates = updates
        try await Task.sleep(for: .milliseconds(180))
        #expect(updates == pausedUpdates && pin.gifFrameImage === paused)
        #expect(!pin.playsGIF)
    }

    @Test @MainActor func printPreviewFreezesTheDisplayedFrameDuringPlayback() async throws {
        _ = NSApplication.shared
        let animation = try #require(PinGIF(data: gif(loopCount: 0)))
        let cover = NSImage(cgImage: animation.firstFrame.pixels, size: .zero)
        let pin = FloatingPin(media: .image(cover, animation: animation), title: "Print fixture")
        let panel = OffscreenPanel(contentRect: CGRect(x: 0, y: 0, width: 200, height: 160),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = pin
        pin.window = panel
        defer { panel.close() }

        let initial = try #require(PinPrintView(pin: pin))
        var next: PinPrintView?
        pin.onGIFFrame = { [weak pin] in
            if next == nil, let pin { next = PinPrintView(pin: pin) }
        }
        pin.setGIFPlaying(false)
        pin.setGIFPlaying(true)
        await waitForFrame { next != nil }
        let snapshot = try #require(next)
        #expect(pin.playsGIF)
        pin.setVisible(false)
        #expect(try grayscale(initial.pixels) < 0.05)
        #expect(try grayscale(snapshot.pixels) > 0.95)
    }

    @Test @MainActor func optedInHistoryReopensTheOriginalAnimatedPayload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = "naveway.gif-history." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let data = try gif(loopCount: 1)
        let animation = try #require(PinGIF(data: data))
        let cover = NSImage(cgImage: animation.firstFrame.pixels, size: .zero)
        let history = PinHistory(baseDirectory: directory)
        let library = PinLibrary(history: history, defaults: defaults)
        let pin = FloatingPin(media: .image(cover, animation: animation), title: "GIF fixture")
        #expect(library.recordClosedImage(pin) == nil)
        defaults.set(true, forKey: PinHistory.enabledKey)
        let job = try #require(library.recordClosedImage(pin))
        await job.value
        let id = try #require(pin.historyID)
        let snapshot = try await PinHistory(baseDirectory: directory).read(id)
        let restored = try #require(snapshot.gif)
        #expect(restored.data == data && restored.frameCount == 2 && restored.loopCount == 1)
        let decoded = await restored.decoder.frame(at: 1)
        let frame = try #require(decoded)
        #expect(try grayscale(frame.pixels) > 0.95)
    }

    @MainActor
    private func waitForFrame(_ ready: () -> Bool) async {
        for _ in 0..<75 {
            if ready() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor @Test func replacementKeepsPanelIdentityAndUndoRestoresTheImageWithoutStaleOCR() async throws {
        let domain = "Naveway.Replace." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        defer { defaults.removePersistentDomain(forName: domain) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        let data = try gif(loopCount: 2)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = try #require(NSImage(data: gif(loopCount: 1, frames: 1)))
        let panel = PinPanel(contentRect: CGRect(x: 20, y: 60, width: 335, height: 215),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let pin = FloatingPin(media: .image(original), title: "First", defaults: defaults) { _ in "original text" }
        pin.window = panel
        pin.setOpacity(0.65)
        pin.setStaysOnTop(false)
        pin.rotate()
        pin.flipped = true
        pin.zoom(by: 2)
        let frame = panel.frame, viewport = pin.viewport, initial = pin.historyID
        let canvas = PinCanvas.Canvas(pin: pin, image: original)
        canvas.frame = panel.contentView?.bounds ?? frame
        panel.contentView = canvas
        await pin.prepareMenuText()?.value
        #expect(pin.canCopyMenuText)
        try await pin.replaceImage(from: url)
        #expect(pin.window === panel && pin.title == url.lastPathComponent && panel.title == pin.title)
        #expect(pin.historyID != initial && pin.hasPreviousImage && pin.gif?.frameCount == 2)
        guard case let .image(cover, _) = pin.media else { Issue.record("Missing GIF"); return }
        canvas.updateImage(cover)
        #expect(canvas.accessibilityLabel() == pin.title)
        let refresh = try #require(pin.onGIFFrame)
        var updates = 0
        pin.onGIFFrame = { refresh(); updates += 1 }
        pin.setGIFPlaying(true)
        await waitForFrame { updates > 0 }
        try #require(updates > 0 && pin.gifFrameImage != nil)
        #expect(pin.viewport == PinViewport() && pin.angle == 0 && !pin.flipped)
        #expect(pin.recognizedText.isEmpty && !pin.canCopyMenuText)
        #expect(panel.frame == frame && pin.opacity == 0.65 && !pin.windowOptions.staysOnTop)
        pin.undoImageReplacement()
        guard case let .image(restored, _) = pin.media else { Issue.record("Missing image"); return }
        canvas.updateImage(restored)
        #expect(canvas.accessibilityLabel() == "First")
        #expect(restored === original && panel.title == "First" && pin.historyID == initial)
        #expect(pin.viewport == viewport && pin.angle == 90 && pin.flipped)
        #expect(pin.gif == nil && !pin.playsGIF && pin.gifFrameImage == nil && !pin.hasPreviousImage)
        #expect(try Data(contentsOf: url) == data)
    }

    @MainActor @Test func invalidAndCancelledReplacementsLeaveTheOriginalUntouched() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data("invalid".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try #require(NSImage(data: gif(loopCount: 0, frames: 1)))
        let pin = FloatingPin(media: .image(image), title: "Original")
        let panel = PinPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        pin.window = panel
        let id = pin.historyID
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 7)
        await #expect(throws: PinReplacement.Failure.unreadable) { try await pin.replaceImage(from: url) }
        let png = try CaptureExport.png(PinOCR.pixels(image, region: nil), dpi: 72)
        try png.write(to: url)
        let pending = Task { try await pin.replaceImage(from: url) }
        pending.cancel()
        try await pending.value
        pin.presentation = .ocr
        #expect(!pin.canReplaceImage)
        try await pin.replaceImage(from: url)
        pin.presentation = nil
        guard case let .image(current, _) = pin.media else { Issue.record("Missing original"); return }
        #expect(current === image && pin.historyID == id && pin.title == "Original")
        #expect(!pin.readingReplacement && !pin.hasPreviousImage && pin.canReplaceImage)
        try await pin.replaceImage(from: url)
        #expect(pin.hasPreviousImage && pin.gif == nil)
        pin.presentation = .annotation(try PinOCR.pixels(image, region: nil), dpi: 72)
        pin.applyAnnotation(png)
        #expect(!pin.hasPreviousImage)
        try await pin.replaceImage(from: url)
        #expect(pin.hasPreviousImage)
        pin.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel))
        #expect(!pin.hasPreviousImage && !pin.canReplaceImage)
    }

    @MainActor @Test func closingAPinDuringReplacementDiscardsThePendingImage() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        try gif(loopCount: 1).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = try #require(NSImage(data: gif(loopCount: 1, frames: 1)))
        let pin = FloatingPin(media: .image(original), title: "Original")
        let panel = PinPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        pin.window = panel
        let id = pin.historyID
        let observer = pin.$readingReplacement.sink { loading in
            if loading { pin.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel)) }
        }
        defer { observer.cancel() }
        try await pin.replaceImage(from: url)
        #expect(!pin.visible && !pin.readingReplacement && !pin.hasPreviousImage)
        #expect(pin.title == "Original" && pin.historyID == id && pin.gif == nil)
    }

    @Test func replacementRejectsOversizedInputBeforeReadingItsBytes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 250_000_001)
        try handle.close()
        #expect(throws: PinReplacement.Failure.tooLarge) { try PinReplacement.read(file) }
    }

    private func gif(loopCount: Int, frames: Int = 2) throws -> Data {
        let data = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
        CGImageDestinationSetProperties(encoder, [kCGImagePropertyGIFDictionary as String:
            [kCGImagePropertyGIFLoopCount as String: loopCount]] as CFDictionary)
        for index in 0..<frames {
            let context = try #require(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(gray: CGFloat(index), alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
            let frame = try #require(context.makeImage())
            CGImageDestinationAddImage(encoder, frame, [kCGImagePropertyGIFDictionary as String:
                [kCGImagePropertyGIFDelayTime as String: index == 0 ? 0.04 : 0.12]] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    private func grayscale(_ image: CGImage) throws -> CGFloat {
        try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB)).redComponent
    }
}

private final class OffscreenPanel: NSPanel {
    override func orderFrontRegardless() {}
    override func orderOut(_ sender: Any?) {}
}
