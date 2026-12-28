import AppKit

struct ScreenshotScrollRegion {
    let scope: WindowPickerScope
    let pixels: CGRect
    var preview: ScrollRegionPreview?

    // Only the captured area is displayed. Round both edges in that raster before adding its origin.
    func normalized(_ part: CGRect) -> CGRect? {
        guard part.width > 0, part.height > 0,
              [part.minX, part.minY, part.maxX, part.maxY].allSatisfy(\.isFinite),
              part.minX >= 0, part.minY >= 0, part.maxX <= 1.000001, part.maxY <= 1.000001,
              (try? scope.display.validated(pixels)) != nil else { return nil }
        let x = (part.minX * pixels.width).rounded(), y = (part.minY * pixels.height).rounded()
        let width = (min(part.maxX, 1) * pixels.width).rounded() - x
        let height = (min(part.maxY, 1) * pixels.height).rounded() - y
        guard width >= 16, height >= 16 else { return nil }
        let size = scope.display.pixels
        return CGRect(x: (pixels.minX + x) / size.width, y: (pixels.minY + y) / size.height,
                      width: width / size.width, height: height / size.height)
    }
}

struct ScreenshotScrollSelection {
    enum Target {
        case region(ScreenshotScrollRegion)
        case window(WindowScrollTarget)
    }

    let target: Target
    let preview: CGImage
    let scale: CGFloat

    init?(target: Target, image: CGImage, scale: CGFloat) {
        guard scale.isFinite, scale > 0, image.width >= 16, image.height >= 16,
              (try? ScrollStitch.validateFrame(width: image.width, height: image.height)) != nil else { return nil }
        if case .region(let selection) = target {
            guard (try? selection.scope.display.validated(selection.pixels)) != nil,
                  selection.pixels.size == CGSize(width: image.width, height: image.height) else { return nil }
        }
        self.target = target
        preview = image
        self.scale = scale
    }

    func matches(width: Int, height: Int, scale: CGFloat) -> Bool {
        preview.width == width && preview.height == height && self.scale == scale
    }

    @MainActor
    func prepareWindow() async throws -> PinnedWindowScrollSource {
        guard case .window(let window) = target else { throw WindowScrollTarget.Failure.changed }
        try window.validate()
        let source = try await PinnedDisplayCapture(display: window.scope.display)
        let pinned = try await PinnedWindowScrollSource(target: window, displaySource: source)
        guard matches(width: pinned.width, height: pinned.height, scale: CGFloat(pinned.pointPixelScale)) else {
            throw WindowScrollTarget.Failure.changed
        }
        return pinned
    }

    @MainActor
    static func window(_ identity: CaptureWindowIdentity, on scope: WindowPickerScope) -> WindowScrollTarget? {
        guard let owner = WindowPickerOwner.current(identity.owner),
              let window = CaptureWindowCandidate.visible().first(where: { $0.identity == identity }) else { return nil }
        return try? WindowScrollTarget(window: window, owner: owner, scope: scope, displays: WindowScrollDisplay.connected())
    }
}
