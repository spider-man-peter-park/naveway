import AppKit

@MainActor
final class PinPrintView: NSView {
    let pixels: CGImage
    private let imageSize: CGSize
    private let transform: CGAffineTransform
    override var isFlipped: Bool { true }

    init?(pin: FloatingPin) {
        guard case let .image(cover, _) = pin.media, cover.size.width.isFinite, cover.size.height.isFinite,
              cover.size.width > 0, cover.size.height > 0,
              let source = try? PinOCR.pixels(pin.gifFrameImage ?? cover, region: nil) else { return nil }
        // Freeze the current frame and orientation, independently of the live window and GIF timer.
        pixels = source
        imageSize = cover.size
        let size = pin.angle % 180 == 0 ? cover.size : CGSize(width: cover.size.height, height: cover.size.width)
        transform = PinViewport().transform(image: cover.size, view: size, angle: pin.angle, flipped: pin.flipped)
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.concatenate(transform)
        context.translateBy(x: 0, y: imageSize.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(pixels, in: CGRect(origin: .zero, size: imageSize))
        context.restoreGState()
    }

    func operation() -> NSPrintOperation {
        let operation = NSPrintOperation(view: self, printInfo: .shared)
        operation.jobTitle = NavewayPreferences.shared.text("Pinned Image")
        operation.showsPrintPanel = true
        operation.printPanel.options.insert(.showsPreview)
        let info = operation.printInfo
        info.orientation = bounds.width > bounds.height ? .landscape : .portrait
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        return operation
    }
}
