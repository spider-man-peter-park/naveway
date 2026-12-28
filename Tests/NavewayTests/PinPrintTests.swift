import AppKit
import Testing
@testable import Naveway

@MainActor
struct PinPrintTests {
    private func image() throws -> NSImage {
        _ = NSApplication.shared
        let context = try #require(CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (x, y, color) in [(0, 80, NSColor.red), (120, 80, .green), (0, 0, .blue), (120, 0, .yellow)] {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: x, y: y, width: 120, height: 80))
        }
        return NSImage(cgImage: try #require(context.makeImage()), size: CGSize(width: 120, height: 80))
    }

    private func corners(_ view: PinPrintView) throws -> String {
        let data = view.dataWithPDF(inside: view.bounds)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        try #require(pdf.numberOfPages == 1)
        let page = try #require(pdf.page(at: 1))
        let frame = page.getBoxRect(.mediaBox)
        try #require(frame.size == view.bounds.size)
        let context = try #require(CGContext(data: nil, width: Int(frame.width), height: Int(frame.height),
                                            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.drawPDFPage(page)
        let samples = try MeasurementPixels(#require(context.makeImage()))
        var result = ""
        for y in [5, samples.height - 6] {
            for x in [5, samples.width - 6] {
                let rgba = samples.rgba(x: x, y: y)
                if rgba.w < 245 { result += "-" }
                else if rgba.x > 180 && rgba.y > 180 { result += "Y" }
                else if rgba.x > 180 { result += "R" }
                else if rgba.y > 180 { result += "G" }
                else if rgba.z > 180 { result += "B" }
                else { result += "?" }
            }
        }
        return result
    }

    @Test func allPrintOrientationsAndFlipsMatchTheImagePin() throws {
        let pin = FloatingPin(media: .image(try image()), title: "Corners")
        for flipped in [false, true] {
            pin.flipped = flipped
            for expected in flipped ? ["GRYB", "YGBR", "BYRG", "RBGY"] : ["RGBY", "BRYG", "YBGR", "GYRB"] {
                let view = try #require(PinPrintView(pin: pin))
                #expect(view.bounds.width == (pin.angle % 180 == 0 ? 120 : 80))
                #expect(try corners(view) == expected)
                pin.rotate()
            }
        }
    }

    @Test func printKeepsSourcePixelsWhileIgnoringWindowDecorationsAndZoom() throws {
        let pin = FloatingPin(media: .image(try image()), title: "Zoom")
        pin.zoom(by: 4)
        pin.setOpacity(0.25)
        pin.setShadow(true)
        let snapshot = try #require(PinPrintView(pin: pin))
        pin.rotate()
        pin.flipped = true
        #expect(snapshot.pixels.width == 240 && snapshot.pixels.height == 160)
        #expect(snapshot.bounds.size == CGSize(width: 120, height: 80))
        #expect(try corners(snapshot) == "RGBY")
        #expect(pin.viewport.zoom == 4 && pin.opacity == 0.25 && pin.shadow)
    }

    @Test func previewUsesTheResultOfAnAppliedAnnotation() throws {
        let pin = FloatingPin(media: .image(try image()), title: "Edited")
        pin.beginAnnotation()
        guard case let .annotation(source, dpi) = pin.presentation else {
            Issue.record("Missing annotation source")
            return
        }
        var mark = AnnotationMark(tool: .rectangle, start: .zero, end: CGPoint(x: 1, y: 1))
        mark.style.filled = true
        let rendered = try #require(AnnotationDrawing.render(source, marks: [mark]))
        pin.applyAnnotation(try CaptureExport.png(rendered, dpi: dpi))
        let view = try #require(PinPrintView(pin: pin))
        #expect(try corners(view) == "RRRR")
    }

    @Test func printingRequiresAVisibleIdleImagePanel() throws {
        let pin = FloatingPin(media: .image(try image()), title: "Ready")
        #expect(!pin.canPrintImage)
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        pin.window = panel
        #expect(pin.canPrintImage)
        pin.selectingRegion = true
        #expect(!pin.canPrintImage)
        pin.selectingRegion = false
        pin.showsOCR = true
        #expect(!pin.canPrintImage)
        pin.showsOCR = false
        pin.beginAnnotation()
        #expect(!pin.canPrintImage)
        pin.presentation = nil
        pin.setVisible(false)
        #expect(!pin.canPrintImage)
    }

    @Test func textAndUnreadableImagesCannotCreateAPrintPreview() throws {
        _ = NSApplication.shared
        let text = FloatingPin(media: .text("Text fixture"), title: "Text")
        #expect(PinPrintView(pin: text) == nil)
        let empty = FloatingPin(media: .image(NSImage(size: .zero)), title: "Empty")
        #expect(PinPrintView(pin: empty) == nil)
    }

    @Test func existingCloseShortcutStillTakesPriorityOverPrint() throws {
        let suite = "Naveway.PrintShortcut." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pin = FloatingPin(media: .image(try image()), title: "Close", defaults: defaults)
        let panel = PrintShortcutPanel(contentRect: CGRect(x: 0, y: 0, width: 160, height: 90),
                                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.delegate = pin
        panel.pin = pin
        pin.window = panel
        defer { if pin.visible { panel.close() } }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1,
                                               windowNumber: panel.windowNumber, context: nil, characters: "p",
                                               charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
        let close = try #require(PinCloseShortcut.recorded(from: key))
        defaults.set(try JSONEncoder().encode(close), forKey: PinCloseShortcut.storageKey)
        try #require(pin.closeShortcut.matches(key))
        #expect(panel.handlePinKey(key))
        #expect(!pin.visible)
    }

    @Test func printKeyUsesCommandAndLeavesOtherBindingsAlone() {
        #expect(PinKeyAction(characters: "p", modifiers: .command) == .printImage)
        #expect(PinKeyAction(characters: "P", modifiers: [.command, .capsLock]) == .printImage)
        #expect(PinKeyAction(characters: "p", modifiers: []) == nil)
        #expect(PinKeyAction(characters: "p", modifiers: [.command, .option]) == nil)
        #expect(PinKeyAction(characters: "P", modifiers: [.command, .shift]) == nil)
    }
}

private final class PrintShortcutPanel: PinPanel {
    override var isKeyWindow: Bool { true }
}
