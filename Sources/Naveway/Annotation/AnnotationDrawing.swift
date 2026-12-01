import AppKit
import CoreText

enum AnnotationTool: String, CaseIterable, Identifiable {
    case rectangle = "Rectangle"
    case oval = "Oval"
    case line = "Line"
    case arrow = "Arrow"
    case pen = "Pen"
    case highlighter = "Highlight"
    case mosaic = "Mosaic"
    case text = "Text"
    case step = "Number"
    case measure = "Measure"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .mosaic: return "square.grid.3x3"
        case .text: return "textformat"
        case .step: return "number.circle"
        case .measure: return "ruler"
        }
    }
}

enum AnnotationInk: String, CaseIterable, Identifiable {
    case red, blue, green, yellow, black, white
    var id: Self { self }
    var color: CGColor {
        let channels: (CGFloat, CGFloat, CGFloat)
        switch self {
        case .red: channels = (0.9, 0.12, 0.16)
        case .blue: channels = (0.08, 0.40, 0.92)
        case .green: channels = (0.06, 0.55, 0.29)
        case .yellow: channels = (1, 0.81, 0.05)
        case .black: channels = (0, 0, 0)
        case .white: channels = (1, 1, 1)
        }
        return CGColor(srgbRed: channels.0, green: channels.1, blue: channels.2, alpha: 1)
    }
}

struct AnnotationMark {
    let tool: AnnotationTool
    let start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var label = ""
    var ink: AnnotationInk = .red
    var weight: CGFloat = 1
    var style = AnnotationStyle()

    func position(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    func bounds(in size: CGSize) -> CGRect {
        let a = position(start, size: size), b = position(end, size: size)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x-a.x), height: abs(b.y-a.y))
    }

    var isValid: Bool {
        if usesBrush { return !points.isEmpty || start != end || style.mask == .brush }
        switch tool {
        case .text: return !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .step: return true
        case .line, .arrow: return start != end
        case .pen: return !points.isEmpty
        default: return start.x != end.x && start.y != end.y
        }
    }
}

// Both the canvas and exported bitmap use source pixels and a top-left origin.
enum AnnotationDrawing {
    static func draw(_ mark: AnnotationMark, in context: CGContext, source: CGImage) {
        let size = CGSize(width: source.width, height: source.height)
        let a = mark.position(mark.start, size: size), b = mark.position(mark.end, size: size)
        let box = mark.bounds(in: size)
        let unit = max(1.5, min(size.width, size.height) / 280) * mark.weight
        let ink = mark.style.customInk?.color ?? mark.ink.color
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(ink)
        context.setFillColor(ink)
        context.setLineWidth(unit)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        switch mark.tool {
        case .rectangle, .oval:
            mark.style.applyStroke(to: context, unit: unit)
            if mark.tool == .rectangle { context.addRect(box) } else { context.addEllipse(in: box) }
            context.drawPath(using: mark.style.filled ? .fillStroke : .stroke)
        case .line, .arrow:
            mark.style.applyStroke(to: context, unit: unit)
            if mark.tool == .arrow && mark.style.head == .concave {
                let length = hypot(b.x-a.x, b.y-a.y)
                guard length > 0 else { return }
                let ux = (b.x-a.x)/length, uy = (b.y-a.y)/length
                let head = min(length*0.55, unit*8), halfWidth = head*0.48
                let notch = CGPoint(x: b.x-ux*head*0.62, y: b.y-uy*head*0.62)
                context.move(to: a); context.addLine(to: notch); context.strokePath()
                context.move(to: b)
                context.addLine(to: CGPoint(x: b.x-ux*head-uy*halfWidth, y: b.y-uy*head+ux*halfWidth))
                context.addLine(to: notch)
                context.addLine(to: CGPoint(x: b.x-ux*head+uy*halfWidth, y: b.y-uy*head-ux*halfWidth))
                context.closePath(); context.fillPath()
                return
            }
            context.move(to: a)
            context.addLine(to: b)
            context.strokePath()
            if mark.tool == .arrow {
                let dx = b.x-a.x, dy = b.y-a.y, length = hypot(dx, dy)
                guard length > 0 else { return }
                let head = min(length * 0.5, unit * 5), ux = dx/length, uy = dy/length
                let base = CGPoint(x: b.x-ux*head, y: b.y-uy*head)
                context.move(to: CGPoint(x: base.x-uy*head*0.5, y: base.y+ux*head*0.5))
                context.addLine(to: b)
                context.addLine(to: CGPoint(x: base.x+uy*head*0.5, y: base.y-ux*head*0.5))
                context.strokePath()
            }
        case .pen:
            mark.style.applyStroke(to: context, unit: unit)
            if a == b && mark.points.allSatisfy({ $0 == mark.start }) {
                context.fillEllipse(in: CGRect(x: a.x - unit / 2, y: a.y - unit / 2, width: unit, height: unit))
                return
            }
            context.move(to: a)
            for point in mark.points { context.addLine(to: mark.position(point, size: size)) }
            context.addLine(to: b)
            context.strokePath()
        case .highlighter, .mosaic:
            let path = mark.maskPath(in: size, unit: unit)
            context.addPath(path)
            if mark.tool == .highlighter {
                context.setAlpha(0.36)
                context.setFillColor(mark.style.highlightColor(ink))
                context.fillPath()
            } else {
                context.clip()
                let area = path.boundingBoxOfPath
                let block = mark.style.blockSize > 0 ? mark.style.blockSize : max(8, unit * 5)
                if mark.style.mosaic == .square {
                    mosaic(source: source, box: area, block: block, in: context)
                } else {
                    AnnotationEffects.mosaic(mark.style.mosaic, source: source, box: area, block: block, in: context)
                }
            }
        case .text:
            text(mark.label, at: a, size: mark.style.fontSize > 0 ? mark.style.fontSize : max(12, unit * 7), style: mark.style, color: ink, centered: false, in: context)
        case .step:
            let radius = max(9, unit * 5)
            AnnotationEffects.badge(mark.style.badge, at: a, radius: radius, in: context)
            let channels = ink.components ?? [0, 0, 0, 1]
            let lightness = channels[0] * 0.3 + channels[1] * 0.59 + channels[2] * 0.11
            let foreground: AnnotationInk = lightness > 0.65 ? .black : .white
            let fontSize = radius * (mark.label.count > 2 ? 0.82 : 1.12)
            text(mark.label, at: a, size: fontSize, style: mark.style, color: foreground.color, centered: true, in: context)
        case .measure:
            context.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.82, blue: 1, alpha: 1))
            context.setLineDash(phase: 0, lengths: [unit*3, unit*2])
            context.stroke(box)
            context.move(to: a)
            context.addLine(to: b)
            context.strokePath()
        }
    }

    private static func text(_ string: String, at point: CGPoint, size: CGFloat, style: AnnotationStyle, color: CGColor,
                             centered: Bool, in context: CGContext) {
        let font = style.font(size: size)
        let string = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ])
        let line = CTLineCreateWithAttributedString(string)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        context.saveGState()
        context.translateBy(x: centered ? point.x-width/2 : point.x,
                            y: centered ? point.y+(ascent-descent)/2 : point.y+ascent)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func mosaic(source: CGImage, box: CGRect, block: CGFloat, in context: CGContext) {
        let rect = box.integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !rect.isEmpty else { return }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(rect)
        guard let region = source.cropping(to: rect) else { return }
        let w = max(1, Int(ceil(rect.width / block))), h = max(1, Int(ceil(rect.height / block)))
        guard let pixels = bitmap(width: w, height: h) else { return }
        pixels.interpolationQuality = .high
        pixels.draw(region, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = pixels.makeImage() else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(small, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func render(_ source: CGImage, marks: [AnnotationMark]) -> CGImage? {
        guard let context = bitmap(width: source.width, height: source.height) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        context.translateBy(x: 0, y: CGFloat(source.height))
        context.scaleBy(x: 1, y: -1)
        for mark in marks where mark.tool != .measure { draw(mark, in: context, source: source) }
        return context.makeImage()
    }
}
