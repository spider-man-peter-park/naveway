import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Recognition and service requests use the bounded preview. Keep a separate, oriented
// export image when the input fits the same pixel budget as an image-service response.
struct ImageTranslationRaster: Sendable {
    static let maximumPixels = 32_000_000
    private static let previewEdge = 4_096
    let preview: CGImage
    let output: CGImage
    let reduced: Bool

    static func preview(from source: CGImageSource) -> CGImage? {
        orientedImage(from: source, limit: previewEdge)
    }

    private static func orientedImage(from source: CGImageSource, limit: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    init?(from source: CGImageSource) {
        guard let image = Self.preview(from: source) else { return nil }
        preview = image
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? image.width
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? image.height
        let edge = max(width, height)
        if edge > Self.previewEdge, edge <= 32_768, width > 0, height > 0, width <= Self.maximumPixels / height,
           let original = Self.orientedImage(from: source, limit: edge) {
            output = original
        } else {
            output = image
        }
        reduced = max(output.width, output.height) < edge
    }
}

struct ImageTranslationPreview: Sendable {
    let result: ImageTranslationResult
    let image: CGImage
    let hasClippedText: Bool

    init(image: CGImage, result: ImageTranslationResult) throws {
        try Task.checkCancellation()
        guard image.width <= ImageTranslationRaster.maximumPixels / max(1, image.height),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ImageTranslationError.renderFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: bounds)
        context.setFillColor(gray: 0, alpha: 1)
        var blocks: [(frame: CGRect, text: String)] = []
        var untranslated: [CGRect] = []
        for region in result.regions {
            try Task.checkCancellation()
            let box = region.frame(in: bounds)
            guard !box.isEmpty else { continue }
            // Quartz draws from the bottom left. Paint every mask first so neighboring text survives.
            let frame = CGRect(x: box.minX, y: bounds.height - box.maxY, width: box.width, height: box.height)
            guard let text = result.translations[region.id] else {
                untranslated.append(frame.integral)
                continue
            }
            // Local OCR line boxes can miss ascenders or descenders on large type.
            // Keep the original text placement and the fixed padding for plugin boxes.
            let padding = region.estimatedLineHeight ? min(12, max(3, ceil(frame.height / 8))) : 3
            context.fill(frame.insetBy(dx: -3, dy: -padding))
            blocks.append((frame, text))
        }
        // Geometry, rather than OCR reading order, determines any reflow.
        untranslated.sort { ($0.minX, $0.minY, $0.width, $0.height) < ($1.minX, $1.minY, $1.width, $1.height) }
        var clipped = false
        for block in blocks {
            try Task.checkCancellation()
            let frame = Self.availableFrame(in: block.frame, avoiding: untranslated)
            if !autoreleasepool(invoking: { Self.draw(block.text, in: frame, on: context) }) {
                clipped = true
            }
        }
        if !untranslated.isEmpty && !blocks.isEmpty {
            // OCR boxes can overlap. Restore these pixels after drawing both
            // masks and glyphs, regardless of the service's reading order.
            try Task.checkCancellation()
            context.saveGState()
            context.clip(to: untranslated)
            context.setBlendMode(.copy)
            context.draw(image, in: bounds)
            context.restoreGState()
        }
        try Task.checkCancellation()
        guard let rendered = context.makeImage() else { throw ImageTranslationError.renderFailed }
        self.image = rendered
        self.result = result
        hasClippedText = clipped
    }

    // Restore the original labels without cutting through a translated glyph.
    // Retain alternatives when a second label might cover the largest strip.
    private static func availableFrame(in frame: CGRect, avoiding labels: [CGRect]) -> CGRect {
        var candidates = [frame]
        for label in labels {
            if label.minX >= frame.maxX { break }
            guard !frame.intersection(label).isEmpty else { continue }
            var pieces: [CGRect] = []
            for area in candidates {
                let cut = area.intersection(label)
                if cut.isEmpty {
                    pieces.append(area)
                    continue
                }
                pieces.append(CGRect(x: area.minX, y: area.minY, width: cut.minX - area.minX, height: area.height))
                pieces.append(CGRect(x: cut.maxX, y: area.minY, width: area.maxX - cut.maxX, height: area.height))
                pieces.append(CGRect(x: area.minX, y: area.minY, width: area.width, height: cut.minY - area.minY))
                pieces.append(CGRect(x: area.minX, y: cut.maxY, width: area.width, height: area.maxY - cut.maxY))
            }
            // Prefer a wide strip at equal area. Bound the search even for a
            // plugin returning hundreds of mutually overlapping rectangles.
            pieces.sort { ($0.width * $0.height, $0.width) > ($1.width * $1.height, $1.width) }
            candidates.removeAll(keepingCapacity: true)
            for piece in pieces where piece.width >= 1 && piece.height >= 1 {
                if !candidates.contains(where: { $0.contains(piece) }) { candidates.append(piece) }
                if candidates.count == 8 { break }
            }
            if candidates.isEmpty { return .zero }
        }
        return candidates[0]
    }

    private static func draw(_ text: String, in box: CGRect, on context: CGContext) -> Bool {
        guard box.width >= 1, box.height >= 1 else { return false }
        let path = CGPath(rect: CGRect(origin: .zero, size: box.size), transform: nil)
        let length = text.utf16.count
        func layout(_ size: CGFloat) -> CTFrame {
            let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
            ])
            let setter = CTFramesetterCreateWithAttributedString(string)
            return CTFramesetterCreateFrame(setter, CFRange(), path, nil)
        }
        func fits(_ frame: CTFrame) -> Bool {
            CTFrameGetVisibleStringRange(frame).length == length
        }
        // A paragraph may have more than two lines. Fit it inside the original OCR bounds.
        var high = box.height * 0.78
        var frame = layout(high)
        if !fits(frame) {
            var low = min(4, high)
            frame = layout(low)
            if fits(frame) {
                for _ in 0..<7 where high - low > 0.1 {
                    let size = (high + low) / 2
                    let attempt = layout(size)
                    if fits(attempt) { low = size; frame = attempt }
                    else { high = size }
                }
            }
        }
        guard let lines = CTFrameGetLines(frame) as? [CTLine], let last = lines.last else { return false }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame, CFRange(location: lines.count - 1, length: 1), &origin)
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(last, nil, &descent, nil)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: box)
        context.translateBy(x: box.minX, y: box.minY - max(0, origin.y - descent) / 2)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        return fits(frame)
    }

    static func pngData(image: CGImage, result: ImageTranslationResult) throws -> Data {
        try Self(image: image, result: result).pngData()
    }

    func pngData() throws -> Data {
        try Task.checkCancellation()
        guard let png = BobOCRImageInput.encode(image, format: .png) else { throw ImageTranslationError.renderFailed }
        return png
    }
}
