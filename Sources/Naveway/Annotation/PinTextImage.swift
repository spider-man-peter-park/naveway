import AppKit

@MainActor
enum PinTextImage {
    enum Failure: String, Error {
        case tooLarge = "This text is too large for an image. The original text is still available."
        case unavailable = "Could not render the image. The original text is still available."
    }

    static let maxHeight: CGFloat = 8192

    static func checkSize(_ size: CGSize) throws {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { throw Failure.unavailable }
        guard size.height <= maxHeight, size.width <= 2048, size.width * size.height <= 6_000_000 else {
            throw Failure.tooLarge
        }
    }

    static func render(_ text: NSAttributedString, background: NSColor, options: PinTextOptions) throws -> NSImage {
        guard text.length > 0 else { throw Failure.unavailable }
        guard text.length <= 200_000 else { throw Failure.tooLarge }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat(options.width), height: maxHeight))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(for: container)
        let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard NSMaxRange(range) == text.length else { throw Failure.tooLarge }
        let bounds = layout.usedRect(for: container).union(layout.boundingRect(forGlyphRange: glyphs, in: container)).integral
        let margin = CGFloat(options.margin)
        let size = CGSize(width: max(1, bounds.width) + 2 * margin, height: bounds.height + 2 * margin)
        try checkSize(size)
        guard let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.unavailable }
        context.translateBy(x: 0, y: size.height * 2)
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        background.setFill()
        NSRect(origin: .zero, size: size).fill()
        let origin = NSPoint(x: margin - bounds.minX, y: margin - bounds.minY)
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
        guard let image = context.makeImage() else { throw Failure.unavailable }
        return NSImage(cgImage: image, size: size)
    }
}
