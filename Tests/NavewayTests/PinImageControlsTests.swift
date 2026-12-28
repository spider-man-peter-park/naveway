import AppKit
import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct PinImageControlsTests {
    @Test func toolbarSeparatesItsIconsFromLightAndDarkImages() throws {
        let pin = FloatingPin(media: .image(NSImage(size: CGSize(width: 400, height: 212))), title: "Sample")
        for scheme in [ColorScheme.light, .dark] {
            let controls = PinImageControls(pin: pin, showsOCRButton: true)
                .fixedSize().environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: controls)
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            // A continuous backing must cover both buttons, even between their glyphs.
            let middle = image.pixelsHigh / 2
            let strip = try (8..<(image.pixelsWide - 8)).map {
                try #require(image.colorAt(x: $0, y: middle))
            }
            #expect(strip.count > 40)
            #expect(strip.allSatisfy { $0.alphaComponent > 0.95 })
        }
    }

    @Test func regionSelectionReplacesBothControlsWithOneReadableCancelAction() throws {
        let pin = FloatingPin(media: .image(NSImage(size: CGSize(width: 400, height: 212))), title: "Sample")
        pin.selectingRegion = true
        for scheme in [ColorScheme.light, .dark] {
            func render(ocr: Bool, width: CGFloat) throws -> NSBitmapImageRep {
                let controls = PinImageControls(pin: pin, showsOCRButton: ocr).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: controls)
                renderer.proposedSize = ProposedViewSize(width: width, height: nil)
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            }
            for width in [CGFloat(130), 390] {
                let image = try render(ocr: true, width: width)
                let withoutOCR = try render(ocr: false, width: width)
                #expect(image.pixelsWide == withoutOCR.pixelsWide)
                #expect(CGFloat(image.pixelsWide) <= width * 2)
                #expect(image.pixelsHigh <= 64)
                let middle = image.pixelsHigh / 2
                let strip = try (8..<(image.pixelsWide - 8)).map { try #require(image.colorAt(x: $0, y: middle)) }
                #expect(strip.allSatisfy { $0.alphaComponent > 0.95 })
            }
        }
    }

    @Test func thumbnailKeepsTheMenuWithoutReservingSpaceForOCR() throws {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 212),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let pin = FloatingPin(media: .image(NSImage(size: window.frame.size)), title: "Sample")
        pin.window = window
        func size(ocr: Bool) -> CGSize {
            NSHostingView(rootView: PinImageControls(pin: pin, showsOCRButton: ocr).fixedSize()).fittingSize
        }
        let full = size(ocr: true)
        let menu = size(ocr: false)
        #expect(full.width > menu.width && full.width + 10 <= 140)
        #expect(menu.width > 15 && menu.height > 15)
        pin.toggleThumbnail()
        #expect(size(ocr: true) == menu)
        pin.toggleThumbnail()
        #expect(size(ocr: true) == full)
    }
}
