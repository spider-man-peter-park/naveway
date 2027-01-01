import AppKit
import ImageIO

/// Only these fixed, opaque panels can be used by the capture check.
enum CaptureCheckPanel: String, CaseIterable {
    case back, front, cover

    var rect: CGRect {
        switch self {
        case .back: CGRect(x: 0, y: 0, width: 160, height: 100)
        case .front: CGRect(x: 80, y: 50, width: 160, height: 100)
        case .cover: CGRect(x: 102, y: 24, width: 104, height: 100)
        }
    }

    var rgb: (Int, Int, Int) {
        switch self {
        case .back: (30, 180, 152)
        case .front: (44, 97, 222)
        case .cover: (234, 60, 73)
        }
    }

    static var extent: CGRect { back.rect.union(front.rect) }

    func frame(on bounds: CGRect) -> CGRect {
        rect.offsetBy(dx: bounds.minX + 78, dy: bounds.minY + 112)
    }

    static let argument = "--capture-check-window"

    @MainActor static func run(_ arguments: [String]) {
        guard arguments.count >= 2, let target = Self(rawValue: arguments[1]) else { exit(64) }
        let options = Array(arguments.dropFirst(2))
        let scrolling = options.last == "--scroll"
        let spanning = options.first == "--span"
        guard options == (spanning ? ["--span"] : []) + (scrolling ? ["--scroll"] : []),
              !spanning || target != .cover, !scrolling || target == .back else { exit(64) }
        let app = NSApplication.shared
        guard app.setActivationPolicy(.accessory) else { exit(1) }
        guard let screen = NSScreen.screens.first else { exit(1) }
        let rect: CGRect
        if spanning {
            guard let frame = WindowBoundsCheckLayout.acrossDisplays()?.frame(for: target) else { exit(1) }
            rect = frame
        } else {
            rect = target.frame(on: CGDisplayBounds(CGMainDisplayID()))
        }
        let bounds = CGRect(x: rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        let panel = CaptureCheckWindow(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.level = .normal
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = true
        panel.title = "Naveway • " + target.rawValue
        let (r, g, b) = target.rgb
        panel.backgroundColor = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255,
                                        blue: CGFloat(b) / 255, alpha: 1)
        if scrolling {
            panel.colorSpace = .sRGB
            let view = ScrollCheckView(frame: CGRect(origin: .zero, size: rect.size))
            view.wantsLayer = true
            panel.contentView = view
        } else if target == .cover {
            panel.contentView = CaptureCheckLabel(frame: CGRect(origin: .zero, size: rect.size))
        }
        // A background launch can hide a panel ordered before AppKit finishes starting.
        DispatchQueue.main.async {
            // AppKit needs an accessory launch to show the panel. Exclude the worker
            // from app launch forwarding before ordering the nonactivating window.
            guard app.setActivationPolicy(.prohibited) else { exit(1) }
            if app.isHidden { app.unhideWithoutActivation() }
            panel.orderFrontRegardless()
            panel.display()
        }
        // EOF also closes the panel if its parent exits before checking the image.
        DispatchQueue.global().async {
            while let bytes = try? FileHandle.standardInput.read(upToCount: 1), scrolling,
                  let byte = bytes.first, let frame = ScrollCheckPattern(rawValue: byte), frame != .stitched {
                DispatchQueue.main.async {
                    guard let view = panel.contentView as? ScrollCheckView else { return }
                    view.pattern = frame
                    view.display()
                    CATransaction.flush()
                }
            }
            exit(0)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { exit(0) }
        withExtendedLifetime(panel) { app.run() }
    }
}

// The upper edge of a spanning fixture deliberately crosses the menu bar.
// AppKit's normal window constraints would move it entirely onto the primary display.
final class CaptureCheckWindow: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class CaptureCheckLabel: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.insetBy(dx: 4, dy: 4).fill()
        for (text, y, size) in [("NAVEWAY", 56.0, 17.0), ("2026", 20.0, 25.0)] {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                                          .foregroundColor: NSColor.black]
            let width = (text as NSString).size(withAttributes: attributes).width
            (text as NSString).draw(at: .init(x: ((bounds.width - width) / 2).rounded(), y: y), withAttributes: attributes)
        }
    }
}

struct CaptureCheckImage {
    let width: Int
    let height: Int
    let mismatches: Int
    let dpiMatches: Bool
    var passed: Bool { mismatches == 0 && dpiMatches }

    /// Decode the exported PNG and check every pixel, including both empty corners.
    init?(png: Data, scale: CGFloat, single: CaptureCheckPanel? = nil, region: WindowBoundsCheckLayout? = nil,
          scroll: ScrollCheckPattern? = nil, scrollPixels: CGRect? = nil) {
        guard [single != nil, region != nil, scroll != nil].filter({ $0 }).count <= 1 else { return nil }
        let size = scroll?.size ?? region?.visible.size ?? single?.rect.size ?? CaptureCheckPanel.extent.size
        let raster = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        let crop = scrollPixels ?? raster
        guard (1...4).contains(scale), scrollPixels == nil || scroll != nil,
              raster.contains(crop), !crop.isEmpty, crop.integral == crop,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let xDPI = props[kCGImagePropertyDPIWidth] as? Double,
              let yDPI = props[kCGImagePropertyDPIHeight] as? Double,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGFloat(image.width) == crop.width, CGFloat(image.height) == crop.height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        width = image.width
        height = image.height
        dpiMatches = abs(xDPI - 72 * scale) < 0.1 && abs(yDPI - 72 * scale) < 0.1
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var errors = 0
        for y in 0..<height {
            for x in 0..<width {
                let position = CGPoint(x: (crop.minX + CGFloat(x) + 0.5) / scale,
                                       y: (crop.minY + CGFloat(y) + 0.5) / scale)
                let pixel = bytes.advanced(by: 4 * (y * width + x))
                let target: CaptureCheckPanel?
                if let scroll { target = scroll.panel(at: position) }
                else if let region { target = region.panel(at: position) }
                else if let single { target = single }
                else if CaptureCheckPanel.front.rect.contains(position) { target = .front }
                else if CaptureCheckPanel.back.rect.contains(position) { target = .back }
                else { target = nil }
                if let (r, g, b) = target?.rgb {
                    if pixel[3] != 255 || abs(Int(pixel[0]) - r) > 12 ||
                        abs(Int(pixel[1]) - g) > 12 || abs(Int(pixel[2]) - b) > 12 { errors += 1 }
                } else if pixel[3] != 0 { errors += 1 }
            }
        }
        mismatches = errors
    }
}
