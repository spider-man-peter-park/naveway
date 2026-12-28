import AppKit
import CoreImage
import CoreText

struct AnnotationStyle {
    enum Stroke: String, CaseIterable { case solid, dashed, dotted }
    enum Head: String, CaseIterable { case plain, concave }
    enum Mask: String, CaseIterable { case rectangle, ellipse, brush }
    enum Mosaic: String, CaseIterable { case square, diamond, crystal, blur }
    enum Badge: String, CaseIterable { case circle, droplet, bubble }
    enum Typeface {
        case system, serif, monospaced
        case installed(CTFont)
    }

    struct RGB {
        let red: CGFloat, green: CGFloat, blue: CGFloat
        var color: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    }

    enum Angle: Hashable { case free, increment(Int), fixed }
    var angle = Angle.free
    var fixedDegrees = 0
    var cornerRadii: [AnnotationTool: CGFloat] = [:]

    func rectangle(_ box: CGRect, for tool: AnnotationTool) -> CGPath {
        guard let requested = cornerRadii[tool], requested.isFinite, requested > 0, !box.isEmpty else {
            return CGPath(rect: box, transform: nil)
        }
        let radius = min(requested, min(box.width, box.height) / 2)
        return CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    var customInk: RGB?
    var filled = false
    var fillInk: RGB?
    var fillOpacity: CGFloat = 1
    var numberInk: RGB?
    var textBackground: RGB?
    var textOutline: RGB?
    var stroke = Stroke.solid
    var head = Head.plain
    var mask = Mask.rectangle
    var mosaic = Mosaic.square
    var badge = Badge.circle
    var typeface = Typeface.system
    var fontSize: CGFloat = 0
    var textLeader = false
    var measurement = AnnotationMeasurement.Mode.inspect
    var edgeTolerance = 12
    var blockSize: CGFloat = 0
    var brightness: CGFloat = 1

    func applyStroke(to context: CGContext, unit: CGFloat) {
        switch stroke {
        case .solid: break
        case .dashed: context.setLineDash(phase: 0, lengths: [unit * 5, unit * 3])
        case .dotted: context.setLineDash(phase: 0, lengths: [0.01, unit * 2.5])
        }
    }

    func font(size: CGFloat) -> CTFont {
        switch typeface {
        case .system: return CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        case .serif: return CTFontCreateWithName("Times New Roman" as CFString, size, nil)
        case .monospaced: return CTFontCreateWithName("Menlo" as CFString, size, nil)
        case .installed(let font): return CTFontCreateCopyWithAttributes(font, size, nil, nil)
        }
    }

    func highlightColor(_ ink: CGColor) -> CGColor {
        guard let channels = ink.components, channels.count >= 3 else { return ink }
        func adjust(_ value: CGFloat) -> CGFloat {
            brightness <= 1 ? value * brightness : value + (1 - value) * min(1, brightness - 1)
        }
        return CGColor(srgbRed: adjust(channels[0]), green: adjust(channels[1]), blue: adjust(channels[2]), alpha: 1)
    }
}

extension AnnotationMark {
    var usesBrush: Bool { tool == .pen || ((tool == .highlighter || tool == .mosaic) && style.mask == .brush) }

    func maskPath(in size: CGSize, unit: CGFloat) -> CGPath {
        let box = bounds(in: size)
        switch style.mask {
        case .rectangle: return style.rectangle(box, for: tool)
        case .ellipse: return CGPath(ellipseIn: box, transform: nil)
        case .brush:
            let origin = position(start, size: size), diameter = max(8, unit * 8)
            let path = CGMutablePath()
            path.move(to: origin)
            for point in points { path.addLine(to: position(point, size: size)) }
            path.addLine(to: position(end, size: size))
            if start == end && points.allSatisfy({ $0 == start }) {
                return CGPath(ellipseIn: CGRect(x: origin.x - diameter/2, y: origin.y - diameter/2,
                                                 width: diameter, height: diameter), transform: nil)
            }
            return path.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }
    }
}

enum AnnotationEffects {
    private static let renderer = CIContext(options: [.cacheIntermediates: false])

    static func mosaic(_ style: AnnotationStyle.Mosaic, source: CGImage, box: CGRect, block: CGFloat, in context: CGContext) {
        let rect = box.integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !rect.isEmpty else { return }
        let crop = CGRect(x: rect.minX, y: CGFloat(source.height) - rect.maxY, width: rect.width, height: rect.height)
        let image = CIImage(cgImage: source).clampedToExtent()
        let filtered: CIImage
        switch style {
        case .square: filtered = image.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block])
        case .diamond:
            let rotation = CGAffineTransform(rotationAngle: .pi / 4)
            filtered = image.transformed(by: rotation).applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block])
                .transformed(by: rotation.inverted())
        case .crystal: filtered = image.applyingFilter("CICrystallize", parameters: [kCIInputRadiusKey: block])
        case .blur: filtered = image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: block * 0.65])
        }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(rect)
        guard let result = renderer.createCGImage(filtered.cropped(to: crop), from: crop) else { return }
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(result, in: CGRect(origin: .zero, size: rect.size))
    }

    static func badge(_ style: AnnotationStyle.Badge, at anchor: CGPoint, radius r: CGFloat, in cg: CGContext) {
        let box = CGRect(x: anchor.x-r, y: anchor.y-r, width: 2*r, height: 2*r)
        switch style {
        case .circle: cg.fillEllipse(in: box)
        case .droplet:
            cg.beginPath()
            cg.move(to: CGPoint(x: anchor.x, y: anchor.y + r * 1.65))
            cg.addQuadCurve(to: CGPoint(x: anchor.x - r, y: anchor.y), control: CGPoint(x: anchor.x-r, y: anchor.y+r*0.55))
            cg.addArc(center: anchor, radius: r, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            cg.addQuadCurve(to: CGPoint(x: anchor.x, y: anchor.y + r * 1.65), control: CGPoint(x: anchor.x+r, y: anchor.y+r*0.55))
            cg.closePath()
            cg.fillPath()
        case .bubble:
            let panel = box.insetBy(dx: -r * 0.27, dy: r * 0.12)
            cg.addPath(CGPath(roundedRect: panel, cornerWidth: r*0.45, cornerHeight: r*0.45, transform: nil))
            cg.fillPath()
            cg.move(to: CGPoint(x: anchor.x-r*0.65,y: panel.maxY-1))
            cg.addLine(to: CGPoint(x: anchor.x-r*0.86,y: panel.maxY+r*0.59))
            cg.addLine(to: CGPoint(x: anchor.x+r*0.15,y: panel.maxY-1))
            cg.closePath(); cg.fillPath()
        }
    }
}
