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

struct FixedCaptureSize: Equatable {
    let width: Int
    let height: Int

    func fits(_ display: CaptureDisplay) -> Bool {
        (try? display.fixed(at: .zero, width: width, height: height)) != nil
    }

    func suggestion(on display: CaptureDisplay) -> Self {
        if fits(display) { return self }
        return Self(width: min(CaptureRegionSettings.defaultWidth, Int(display.pixels.width)),
                    height: min(CaptureRegionSettings.defaultHeight, Int(display.pixels.height)))
    }

    struct Draft: Equatable {
        var width: String
        var height: String

        init(_ size: FixedCaptureSize) {
            width = String(size.width)
            height = String(size.height)
        }

        func validated(on display: CaptureDisplay) -> FixedCaptureSize? {
            guard let width = Self.pixels(width), let height = Self.pixels(height) else { return nil }
            let size = FixedCaptureSize(width: width, height: height)
            return size.fits(display) ? size : nil
        }

        private static func pixels(_ value: String) -> Int? {
            let digits = value.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .widthInsensitive, locale: nil)
            guard digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(digits)
        }
    }
}

struct CaptureRegionSettings: Equatable {
    enum Style: String, CaseIterable {
        case drag = "Drag", fixed = "Fixed size", previous = "Last region"
    }

    static let styleKey = "capture.regionStyle"
    static let widthKey = "capture.fixedWidth"
    static let heightKey = "capture.fixedHeight"
    static let ratioKey = "capture.aspectRatio"
    static let hintsKey = "capture.showsSelectionHints"
    static let defaultWidth = 640
    static let defaultHeight = 480

    let style: Style
    let width: Int
    let height: Int
    let ratio: CaptureRatio
    let showsHints: Bool

    init(style: Style, width: Int, height: Int, ratio: CaptureRatio, showsHints: Bool = true) {
        self.style = style
        self.width = width
        self.height = height
        self.ratio = ratio
        self.showsHints = showsHints
    }

    init(defaults: UserDefaults = .standard) {
        self.init(style: defaults.string(forKey: Self.styleKey).flatMap(Style.init(rawValue:)) ?? .drag,
                  width: defaults.object(forKey: Self.widthKey) as? Int ?? Self.defaultWidth,
                  height: defaults.object(forKey: Self.heightKey) as? Int ?? Self.defaultHeight,
                  ratio: defaults.string(forKey: Self.ratioKey).flatMap(CaptureRatio.init(rawValue:)) ?? .free,
                  showsHints: defaults.object(forKey: Self.hintsKey) as? Bool ?? true)
    }

    var interactiveMode: DisplayRegionOverlay.Mode {
        style == .fixed ? .fixed(width, height) : .ratio(ratio)
    }

    func fits(on display: CaptureDisplay) -> Bool {
        style != .fixed || FixedCaptureSize(width: width, height: height).fits(display)
    }

    func forScreenshotRequest(on displays: [CaptureDisplay]) -> Self {
        guard style == .fixed, !displays.isEmpty, !displays.contains(where: fits(on:)) else { return self }
        return Self(style: .drag, width: width, height: height, ratio: .free, showsHints: showsHints)
    }
}

struct MeasurementPixels {
    struct Sample: Equatable {
        let red: Int
        let green: Int
        let blue: Int

        var hex: String { hex(includingPrefix: true) }
        func hex(includingPrefix: Bool) -> String {
            String(format: includingPrefix ? "#%02X%02X%02X" : "%02X%02X%02X", red, green, blue)
        }
        var packedRGB: Int { (red << 16) | (green << 8) | blue }
        var color: CGColor {
            CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        }
    }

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

    func rgba(x: Int, y: Int) -> SIMD4<UInt8> {
        let offset = (y * width + x) * 4
        return SIMD4(pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3])
    }

    func color(at point: CGPoint) -> Sample? {
        guard let (x, y) = pixel(at: point) else { return nil }
        let offset = (y * width + x) * 4
        let alpha = Int(pixels[offset + 3])
        guard alpha > 0 else { return nil }
        func channel(_ index: Int) -> Int {
            min(255, (Int(pixels[offset + index]) * 255 + alpha / 2) / alpha)
        }
        return Sample(red: channel(0), green: channel(1), blue: channel(2))
    }

    func hex(at point: CGPoint, includingPrefix: Bool = true) -> String? {
        color(at: point)?.hex(includingPrefix: includingPrefix)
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
            for channel in 0..<4 where abs(Int(pixels[offset + channel]) - Int(pixels[anchor + channel])) > limit { return false }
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

extension MeasurementPixels.Sample {
    init?(color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        guard [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].allSatisfy(\.isFinite) else { return nil }
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        self.init(red: byte(rgb.redComponent), green: byte(rgb.greenComponent), blue: byte(rgb.blueComponent))
    }
}

struct RegionSelectionOutline: Equatable {
    static let patternKey = "capture.selectionOutlinePattern"
    static let colorKey = "capture.selectionOutlineRGB"
    static let defaultColor = 0xFFFFFF

    enum Pattern: String, CaseIterable, Identifiable {
        case solid = "Solid"
        case dashed = "Dashed"

        var id: Self { self }
    }

    let pattern: Pattern
    private let rgb: Int

    init(pattern: Pattern = .solid, rgb: Int = Self.defaultColor) {
        self.pattern = pattern
        self.rgb = (0...Self.defaultColor).contains(rgb) ? rgb : Self.defaultColor
    }

    init(defaults: UserDefaults) {
        self.init(pattern: defaults.string(forKey: Self.patternKey).flatMap(Pattern.init(rawValue:)) ?? .solid,
                  rgb: defaults.object(forKey: Self.colorKey) as? Int ?? Self.defaultColor)
    }

    var hex: String { String(format: "#%06X", rgb) }

    static func parseHex(_ text: String) -> Int? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if value.first == "#" { value = value.dropFirst() }
        guard value.utf8.count == 6, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return Int(value, radix: 16)
    }

    var color: NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var contrastColor: NSColor {
        let red = (rgb >> 16) & 255, green = (rgb >> 8) & 255, blue = rgb & 255
        return red * 299 + green * 587 + blue * 114 < 117_000 ? .white : .black
    }

    var dash: [CGFloat] { pattern == .dashed ? [6, 4] : [] }

    func draw(in rect: CGRect) {
        let outline = NSBezierPath(rect: rect)
        let segments = dash
        if !segments.isEmpty { outline.setLineDash(segments, count: segments.count, phase: 0) }
        contrastColor.setStroke()
        outline.lineWidth = 4
        outline.stroke()
        color.setStroke()
        outline.lineWidth = 2
        outline.stroke()
    }
}

struct CaptureAppearance {
    static let includesCursorKey = "capture.includesCursor"
    static let includesHexPrefixKey = "capture.includesColorHexPrefix"
    static let radiusKey = "capture.cornerRadius"
    static let shadowKey = "capture.shadow"

    let radius: Int
    let shadow: Bool

    init(radius: Int, shadow: Bool) {
        self.radius = radius
        self.shadow = shadow
    }

    init(defaults: UserDefaults = .standard) {
        self.init(radius: defaults.integer(forKey: Self.radiusKey), shadow: defaults.bool(forKey: Self.shadowKey))
    }

    func png(_ image: CGImage, dpi: Double?) throws -> Data {
        try CaptureExport.png(Self.apply(to: image, radius: radius, shadow: shadow), dpi: dpi)
    }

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
            context.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.43))
            // Composite the shadow from the clipped raster's alpha, including transparent window edges.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        context.saveGState()
        context.addPath(mask)
        context.clip()
        context.draw(source, in: bounds)
        context.restoreGState()
        if shadow { context.endTransparencyLayer() }
        guard let result = context.makeImage() else { throw DisplayCaptureError.noImage }
        return result
    }
}
