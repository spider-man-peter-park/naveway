import AppKit
import SwiftUI

@MainActor
final class ScreenshotPin {
    private var window: NSPanel?

    func show(_ image: NSImage) {
        window?.close()
        let scale = min(1, 480 / max(image.size.width, image.size.height, 1))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Naveway Capture"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view
        panel.center()
        panel.orderFrontRegardless()
        window = panel
    }
}

struct CaptureAnnotationView: View {
    let image: CGImage
    let onApply: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var marks: [CGRect] = []
    @ViewState private var pending: CGRect?
    @ViewState private var measurement: CGRect?
    @ViewState private var measuring = false
    @ViewState private var message: String?

    var body: some View {
        VStack {
            Group {
                GeometryReader { geometry in
                    let scale = min(geometry.size.width / CGFloat(image.width),
                                    geometry.size.height / CGFloat(image.height))
                    let width = CGFloat(image.width) * scale
                    let height = CGFloat(image.height) * scale
                    ZStack {
                        Image(decorative: image, scale: 1).resizable()
                        Canvas { context, size in
                            for mark in marks {
                                context.stroke(Path(inImage(mark, size: size)), with: .color(.red), lineWidth: 3)
                            }
                            if let overlay = pending ?? (measuring ? measurement : nil) {
                                context.stroke(Path(inImage(overlay, size: size)),
                                               with: .color(measuring ? .cyan : .red), lineWidth: 3)
                            }
                        }
                    }
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3).onChanged { drag in
                        let a = normalized(drag.startLocation, width: width, height: height)
                        let b = normalized(drag.location, width: width, height: height)
                        pending = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                         width: abs(a.x - b.x), height: abs(a.y - b.y))
                    }.onEnded { _ in
                        if let pending, pending.width > 0, pending.height > 0 {
                            if measuring { measurement = pending }
                            else { marks.append(pending) }
                        }
                        pending = nil
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack {
                    Picker("Tool", selection: $measuring) {
                        Text("Rectangle").tag(false)
                        Text("Measure").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if measuring, let measure = pending ?? measurement {
                        let width = Int((measure.width * CGFloat(image.width)).rounded())
                        let height = Int((measure.height * CGFloat(image.height)).rounded())
                        Text("\(width) × \(height) px").monospacedDigit()
                    } else {
                        Text(measuring ? "Drag to measure in image pixels." : "Drag to draw a red rectangle.")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Undo") { if !marks.isEmpty { marks.removeLast() } }.disabled(marks.isEmpty)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Apply") {
                        if let edited = render(image) { onApply(edited) }
                        else { message = "The annotated image could not be rendered." }
                    }.keyboardShortcut(.defaultAction).disabled(marks.isEmpty)
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 390)
    }

    private func normalized(_ point: CGPoint, width: CGFloat, height: CGFloat) -> CGPoint {
        CGPoint(x: min(max(point.x / max(width, 1), 0), 1),
                y: min(max(point.y / max(height, 1), 0), 1))
    }

    private func inImage(_ mark: CGRect, size: CGSize) -> CGRect {
        CGRect(x: mark.minX * size.width, y: mark.minY * size.height,
               width: mark.width * size.width, height: mark.height * size.height)
    }

    private func render(_ image: CGImage) -> Data? {
        let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.setStrokeColor(NSColor.systemRed.cgColor)
        context.setLineWidth(max(3, min(size.width, size.height) / 240))
        for mark in marks {
            var rect = inImage(mark, size: size)
            rect.origin.y = size.height - rect.maxY
            context.stroke(rect)
        }
        guard let result = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
    }
}
