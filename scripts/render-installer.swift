import AppKit

// Draw only the artwork. Finder supplies both draggable items and their localized labels.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let width = 768, height = 512
let ink = NSColor(srgbRed: 0.09, green: 0.21, blue: 0.20, alpha: 1)
let jade = NSColor(srgbRed: 0.18, green: 0.37, blue: 0.34, alpha: 1)
guard let landscape = NSImage(contentsOfFile: "Brand/Installer/River.png"),
      let mark = NSImage(contentsOfFile: "Brand/Exports/Mark.png"),
      let mask = mark.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Missing Naveway installer artwork")
}

func text(_ value: String, y: CGFloat, font: NSFont, color: NSColor, tracking: CGFloat = 0) {
    let label = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color, .kern: tracking])
    let size = label.size()
    label.draw(at: NSPoint(x: (CGFloat(width) - size.width) / 2, y: CGFloat(height) - y - size.height / 2))
}

func draw() {
    landscape.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
    let title = NSFont.systemFont(ofSize: 43, weight: .semibold)
    let face = title.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 43) } ?? title
    text("Naveway", y: 57, font: face, color: ink, tracking: -1.3)

    // A small vermilion imprint of the Confluence mark beside the wordmark.
    let titleWidth = ("Naveway" as NSString).size(withAttributes: [.font: face, .kern: -1.3]).width
    let seal = CGRect(x: (CGFloat(width) + titleWidth) / 2 + 10, y: 454, width: 20, height: 20)
    NSColor(srgbRed: 0.76, green: 0.30, blue: 0.19, alpha: 1).setFill()
    NSBezierPath(roundedRect: seal, xRadius: 4, yRadius: 4).fill()
    let context = NSGraphicsContext.current!.cgContext
    context.saveGState()
    context.clip(to: seal.insetBy(dx: 1.2, dy: 1.2), mask: mask)
    NSColor(srgbRed: 1, green: 0.95, blue: 0.85, alpha: 1).setFill()
    seal.fill()
    context.restoreGState()

    text("将 Naveway 拖入「应用程序」文件夹", y: 104, font: .systemFont(ofSize: 17, weight: .medium), color: ink)
    text("Drag Naveway to Applications", y: 129, font: .systemFont(ofSize: 14), color: jade, tracking: 0.2)

    let path = NSBezierPath()
    path.move(to: CGPoint(x: 309, y: 289))
    path.curve(to: CGPoint(x: 455, y: 289), controlPoint1: CGPoint(x: 353, y: 316),
               controlPoint2: CGPoint(x: 409, y: 316))
    path.lineCapStyle = .round
    path.lineWidth = 3
    path.setLineDash([4, 8], count: 2, phase: 0)
    jade.setStroke()
    path.stroke()
    let tip = NSBezierPath()
    tip.move(to: CGPoint(x: 440, y: 285))
    tip.line(to: CGPoint(x: 460, y: 286))
    tip.line(to: CGPoint(x: 451, y: 304))
    tip.lineWidth = 3.5
    tip.lineJoinStyle = .round
    tip.lineCapStyle = .round
    tip.stroke()
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    let file = scale == 1 ? "Installer.png" : "Installer@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
}
