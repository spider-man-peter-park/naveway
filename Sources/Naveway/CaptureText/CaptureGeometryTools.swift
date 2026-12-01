import AppKit

enum CaptureRatio: String, CaseIterable, Identifiable {
    case free = "Free", square = "1:1", landscape = "4:3", wide = "16:9", portrait = "9:16"
    var id: Self { self }
    var units: (Int, Int)? {
        switch self {
        case .free: nil
        case .square: (1, 1)
        case .landscape: (4, 3)
        case .wide: (16, 9)
        case .portrait: (9, 16)
        }
    }

    func region(from origin: CGPoint, to end: CGPoint, display: CaptureDisplay) -> CGRect {
        guard let (w, h) = units else { return display.drag(from: origin, to: end) }
        let a = display.localPixels(origin), b = display.localPixels(end)
        let span = min(abs(b.x - a.x) / CGFloat(w), abs(b.y - a.y) / CGFloat(h)).rounded(.down)
        let width = span * CGFloat(w), height = span * CGFloat(h)
        return CGRect(x: b.x < a.x ? a.x - width : a.x, y: b.y < a.y ? a.y - height : a.y,
                      width: width, height: height)
    }
}

struct MeasurementPixels {
    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        guard width > 0, height > 0, width <= 50_000_000 / height else { throw DisplayCaptureError.noImage }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let converted = buffer.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: rect)
            return true
        }
        guard converted else { throw DisplayCaptureError.noImage }
        pixels = buffer
    }

    func hex(at point: CGPoint) -> String? {
        guard let (x, y) = pixel(at: point) else { return nil }
        let i = (y * width + x) * 4
        return String(format: "#%02X%02X%02X", pixels[i], pixels[i+1], pixels[i+2])
    }

    private func pixel(at point: CGPoint) -> (Int, Int)? {
        guard point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0,
              point.x < CGFloat(width), point.y < CGFloat(height) else { return nil }
        return (Int(point.x), Int(point.y))
    }

    func span(at point: CGPoint, tolerance: Int, inside selection: CGRect? = nil) -> CGRect? {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let clip = bounds.intersection(selection?.integral ?? bounds)
        guard !clip.isEmpty, clip.contains(point), let (x, y) = pixel(at: point) else { return nil }
        let anchor = (y * width + x) * 4
        let limit = max(0, min(255, tolerance))
        func matches(_ px: Int, _ py: Int) -> Bool {
            let offset = (py * width + px) * 4
            for channel in 0..<3 where abs(Int(pixels[offset + channel]) - Int(pixels[anchor + channel])) > limit { return false }
            return true
        }
        var left = x, right = x, top = y, bottom = y
        while left > Int(clip.minX), matches(left - 1, y) { left -= 1 }
        while right + 1 < Int(clip.maxX), matches(right + 1, y) { right += 1 }
        while top > Int(clip.minY), matches(x, top - 1) { top -= 1 }
        while bottom + 1 < Int(clip.maxY), matches(x, bottom + 1) { bottom += 1 }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}

enum CaptureAppearance {
    static func apply(to source: CGImage, radius: Int, shadow: Bool) throws -> CGImage {
        let radius = max(0, min(CGFloat(radius), CGFloat(min(source.width, source.height)) / 2))
        guard radius > 0 || shadow else { return source }
        let pad = shadow ? 18 : 0
        let width = source.width + 2 * pad, height = source.height + 2 * pad
        guard width <= 50_000_000 / height,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw DisplayCaptureError.noImage }
        let bounds = CGRect(x: pad, y: pad, width: source.width, height: source.height)
        let mask = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if shadow {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.43))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(mask)
            context.fillPath()
            context.restoreGState()
            // Clear the shadow caster wherever the original image itself belongs.
            context.saveGState()
            context.addPath(mask)
            context.clip()
            context.clear(bounds)
            context.restoreGState()
        }
        context.addPath(mask)
        context.clip()
        context.draw(source, in: bounds)
        guard let result = context.makeImage() else { throw DisplayCaptureError.noImage }
        return result
    }
}
