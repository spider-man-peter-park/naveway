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
    var measurement: AnnotationMeasurement?

    var isExportable: Bool { tool != .measure || measurement != nil }

    func position(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    func endpoint(for point: CGPoint, in size: CGSize, holdingShift: Bool) -> CGPoint {
        guard tool == .line || tool == .arrow, size.width > 0, size.height > 0 else { return point }
        let constraint: AnnotationStyle.Angle = holdingShift && style.angle == .free ? .increment(45) : style.angle
        guard constraint != .free else { return point }
        let origin = position(start, size: size)
        let raw = position(point, size: size)
        let dx = raw.x - origin.x, dy = raw.y - origin.y
        let radians: CGFloat
        switch constraint {
        case .free: return point
        case .increment(let step):
            guard step > 0 else { return point }
            let unit = CGFloat(step) * .pi / 180
            radians = (atan2(dy, dx) / unit).rounded() * unit
        case .fixed:
            radians = CGFloat(style.fixedDegrees) * .pi / 180
        }

        // Work in source pixels so a diagonal keeps the same angle on non-square images.
        let x = abs(cos(radians)) < 1e-12 ? 0 : cos(radians)
        let y = abs(sin(radians)) < 1e-12 ? 0 : sin(radians)
        var length = hypot(dx, dy)
        if x != 0 { length = min(length, ((x > 0 ? size.width : 0) - origin.x) / x) }
        if y != 0 { length = min(length, ((y > 0 ? size.height : 0) - origin.y) / y) }
        guard length > 0 else { return start }
        return CGPoint(x: min(1, max(0, (origin.x + length * x) / size.width)),
                       y: min(1, max(0, (origin.y + length * y) / size.height)))
    }

    func bounds(in size: CGSize) -> CGRect {
        let a = position(start, size: size), b = position(end, size: size)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x-a.x), height: abs(b.y-a.y))
    }

    var isValid: Bool {
        if usesBrush { return !points.isEmpty || start != end || style.mask == .brush }
        switch tool {
        case .text:
            return !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!style.textLeader || start != end)
        case .step: return true
        case .line, .arrow: return start != end
        case .pen: return !points.isEmpty
        case .measure where style.measurement != .inspect: return measurement != nil
        default: return start.x != end.x && start.y != end.y
        }
    }
}

// Both the canvas and exported bitmap use source pixels and a top-left origin.
enum AnnotationDrawing {
    static func strokeWidth(for size: CGSize, weight: CGFloat) -> CGFloat {
        max(1.5, min(size.width, size.height) / 280) * weight
    }

    static func automaticFontSize(for tool: AnnotationTool, unit: CGFloat) -> CGFloat {
        tool == .step ? max(9, unit * 5) * 1.12 : max(12, unit * 7)
    }

    static func draw(_ mark: AnnotationMark, in context: CGContext, source: CGImage) {
        let size = CGSize(width: source.width, height: source.height)
        let a = mark.position(mark.start, size: size), b = mark.position(mark.end, size: size)
        let box = mark.bounds(in: size)
        let unit = strokeWidth(for: size, weight: mark.weight)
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
            if mark.style.filled {
                let fill = mark.style.fillInk?.color ?? ink
                context.setFillColor(fill.copy(alpha: mark.style.fillOpacity) ?? fill)
            }
            if mark.tool == .rectangle { context.addPath(mark.style.rectangle(box, for: .rectangle)) } else { context.addEllipse(in: box) }
            context.drawPath(using: mark.style.filled ? .fillStroke : .stroke)
        case .line, .arrow:
            mark.style.applyStroke(to: context, unit: unit)
            drawLine(from: a, to: b, arrow: mark.tool == .arrow ? mark.style.head : nil, unit: unit, in: context)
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
            guard !mark.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let fontSize = mark.style.fontSize > 0 ? mark.style.fontSize : automaticFontSize(for: .text, unit: unit)
            let leader = mark.style.textLeader && a != b
            if leader {
                drawLine(from: b, to: a, arrow: .plain, unit: unit, in: context)
            }
            tag(mark.label, near: leader ? b : a, imageSize: size, fontSize: fontSize, style: mark.style,
                color: ink, placement: leader ? .callout : .text, in: context)
        case .step:
            drawBadge(mark, at: a, imageSize: size, unit: unit, ink: ink, in: context)
        case .measure:
            if let measurement = mark.measurement {
                drawMeasurement(measurement, style: mark.style, imageSize: size, ink: ink, unit: unit, in: context)
            } else if mark.style.measurement == .inspect || mark.style.measurement == .automatic {
                context.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.82, blue: 1, alpha: 1))
                context.setLineDash(phase: 0, lengths: [unit * 3, unit * 2])
                context.stroke(box)
                if mark.style.measurement == .inspect { drawLine(from: a, to: b, arrow: nil, unit: unit, in: context) }
            }
        }
    }

    private static func drawLine(from start: CGPoint, to end: CGPoint, arrow: AnnotationStyle.Head?, unit: CGFloat,
                                 in context: CGContext) {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        if arrow == .concave, length > 0 {
            let ux = dx / length, uy = dy / length
            let head = min(length * 0.55, unit * 8), halfWidth = head * 0.48
            let notch = CGPoint(x: end.x - ux * head * 0.62, y: end.y - uy * head * 0.62)
            context.move(to: start)
            context.addLine(to: notch)
            context.strokePath()
            context.move(to: end)
            context.addLine(to: CGPoint(x: end.x - ux * head - uy * halfWidth, y: end.y - uy * head + ux * halfWidth))
            context.addLine(to: notch)
            context.addLine(to: CGPoint(x: end.x - ux * head + uy * halfWidth, y: end.y - uy * head - ux * halfWidth))
            context.closePath()
            context.fillPath()
            return
        }

        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        guard arrow == .plain, length > 0 else { return }
        let head = min(length * 0.5, unit * 5), ux = dx / length, uy = dy / length
        let base = CGPoint(x: end.x - ux * head, y: end.y - uy * head)
        // Dashes belong to the shaft. A gap at the join can erase the point.
        context.setLineDash(phase: 0, lengths: [])
        context.move(to: CGPoint(x: base.x - uy * head * 0.5, y: base.y + ux * head * 0.5))
        context.addLine(to: end)
        context.addLine(to: CGPoint(x: base.x + uy * head * 0.5, y: base.y - ux * head * 0.5))
        context.strokePath()
    }

    private static func drawMeasurement(_ measurement: AnnotationMeasurement, style: AnnotationStyle, imageSize: CGSize,
                                        ink: CGColor, unit: CGFloat, in context: CGContext) {
        let anchor: CGPoint
        let swatch: CGColor?
        switch measurement.shape {
        case let .length(start, end):
            drawLine(from: start, to: end, arrow: nil, unit: unit, in: context)
            let horizontal = start.y == end.y
            let offset = max(3, unit * 2.5)
            let dx = horizontal ? 0 : offset, dy = horizontal ? offset : 0
            for endpoint in [start, end] {
                context.move(to: CGPoint(x: endpoint.x - dx, y: endpoint.y - dy))
                context.addLine(to: CGPoint(x: endpoint.x + dx, y: endpoint.y + dy))
            }
            context.strokePath()
            anchor = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            swatch = nil
        case .area(let rect):
            context.setLineDash(phase: 0, lengths: [unit * 4, unit * 2.5])
            context.stroke(rect)
            anchor = CGPoint(x: rect.midX, y: rect.minY)
            swatch = nil
        case let .color(point, sample):
            let radius = max(3, unit * 2)
            context.strokeEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                             width: radius * 2, height: radius * 2))
            anchor = point
            swatch = sample.color
        }
        let fontSize = style.fontSize > 0 ? style.fontSize : automaticFontSize(for: .measure, unit: unit)
        tag(measurement.label, near: anchor, imageSize: imageSize, fontSize: fontSize, style: style, color: ink,
            swatch: swatch, in: context)
    }

    private static func drawBadge(_ mark: AnnotationMark, at point: CGPoint, imageSize: CGSize,
                                  unit: CGFloat, ink: CGColor, in context: CGContext) {
        guard !mark.label.isEmpty else { return }
        let style = mark.style
        let minimum = max(9, unit * 5)
        let size = style.fontSize > 0 ? style.fontSize : automaticFontSize(for: .step, unit: unit)
        let line = textLine(mark.label, font: style.font(size: size),
                            color: style.numberInk?.color ?? contrastBackground(for: ink))
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard !glyphs.isEmpty else { return }
        let radius = max(minimum, hypot(glyphs.width, glyphs.height) / 2 + max(2, size * 0.18))
        let halfWidth = radius * (style.badge == .bubble ? 1.27 : 1)
        let bottom = radius * (style.badge == .droplet ? 1.65 : style.badge == .bubble ? 1.47 : 1)
        let scale = min(1, imageSize.width / (2 * halfWidth), imageSize.height / (radius + bottom))
        let x = min(max(point.x, halfWidth * scale), imageSize.width - halfWidth * scale)
        let y = min(max(point.y, radius * scale), imageSize.height - bottom * scale)
        context.translateBy(x: x, y: y)
        context.scaleBy(x: scale, y: scale)
        AnnotationEffects.badge(style.badge, at: .zero, radius: radius, in: context)
        draw(line, at: CGPoint(x: -glyphs.midX, y: glyphs.midY), in: context)
    }

    private static func textLine(_ string: String, font: CTFont, color: CGColor, outline: CGColor? = nil) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        if let outline {
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = outline
            // Negative widths preserve the glyph fill under the stroke.
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -4
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    private enum Placement { case measurement, text, callout }

    private static func tag(_ string: String, near anchor: CGPoint, imageSize: CGSize, fontSize: CGFloat,
                            style: AnnotationStyle, color: CGColor, swatch: CGColor? = nil, placement: Placement = .measurement,
                            in context: CGContext) {
        let line = textLine(string, font: style.font(size: fontSize), color: color,
                            outline: placement == .measurement ? nil : style.textOutline?.color)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let padding = max(3, fontSize * 0.22)
        let swatchWidth = swatch == nil ? 0 : fontSize * 0.8
        let leading = swatch == nil ? padding : padding * 2 + swatchWidth
        let width = textWidth + leading + padding, height = ascent + descent + padding * 2
        let margin = min(2, imageSize.width / 4, imageSize.height / 4)
        let scale = min(1, (imageSize.width - margin * 2) / width, (imageSize.height - margin * 2) / height)
        let scaledWidth = width * scale, scaledHeight = height * scale
        let gap = padding * scale
        let above = anchor.y - scaledHeight - gap
        let preferredX = anchor.x - (placement == .text ? gap : scaledWidth / 2)
        let preferredY = switch placement {
        case .measurement: above >= margin ? above : anchor.y + gap
        case .text: anchor.y - gap
        case .callout: anchor.y - scaledHeight / 2
        }
        let x = min(max(preferredX, margin), imageSize.width - scaledWidth - margin)
        let y = min(max(preferredY, margin), imageSize.height - scaledHeight - margin)

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: x, y: y)
        context.scaleBy(x: scale, y: scale)
        let background = placement == .measurement ? nil : style.textBackground?.color
        if placement != .text || background != nil {
            context.setFillColor(background ?? contrastBackground(for: color))
            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                                   cornerWidth: padding, cornerHeight: padding, transform: nil))
            context.fillPath()
        }
        if let swatch {
            let box = CGRect(x: padding, y: (height - swatchWidth) / 2, width: swatchWidth, height: swatchWidth)
            context.setFillColor(swatch)
            context.fill(box)
            context.setStrokeColor(color)
            context.setLineWidth(1)
            context.stroke(box)
        }
        draw(line, at: CGPoint(x: leading, y: padding + ascent), in: context)
    }

    private static func contrastBackground(for color: CGColor) -> CGColor {
        let channels = color.components ?? [0, 0, 0]
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let luminance = linear(channels[0]) * 0.2126 + linear(channels[1]) * 0.7152 + linear(channels[2]) * 0.0722
        return CGColor(gray: luminance > 0.179 ? 0 : 1, alpha: 1)
    }

    private static func draw(_ line: CTLine, at baseline: CGPoint, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: baseline.x, y: baseline.y)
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
        for mark in marks where mark.isExportable { draw(mark, in: context, source: source) }
        return context.makeImage()
    }
}
