import AppKit
import ScreenCaptureKit

struct WindowScrollTarget {
    let window: CaptureWindowCandidate
    let owner: WindowPickerOwner
    let scope: WindowPickerScope
    let coverage: WindowScrollCoverage

    init(window: CaptureWindowCandidate, owner: WindowPickerOwner, scope: WindowPickerScope, displays: [WindowScrollDisplay]) throws {
        guard window.isNormal, let coverage = WindowScrollCoverage(window: window.frame, selected: scope, available: displays) else {
            throw Failure.outsideDisplay
        }
        self.window = window
        self.owner = owner
        self.scope = scope
        self.coverage = coverage
    }

    func isCurrent(owner: WindowPickerOwner?, windows: [CaptureWindowCandidate]) -> Bool {
        owner == self.owner && windows.contains(window)
    }

    @MainActor func validate() throws {
        try coverage.validate(window: window.frame, selected: scope, connected: WindowScrollDisplay.connected())
        guard isCurrent(owner: WindowPickerOwner.current(window.identity.owner), windows: CaptureWindowCandidate.visible()) else {
            throw Failure.changed
        }
    }

    enum Failure: LocalizedError {
        case outsideDisplay, changed, nativeBounds

        var errorDescription: String? {
            switch self {
            case .outsideDisplay: return "Choose a window within one display or fully covered by adjacent displays with mirroring turned off."
            case .changed: return "The selected window closed, moved, or changed size."
            case .nativeBounds: return "macOS did not report one full native raster for the selected window."
            }
        }
    }
}

@MainActor
struct PinnedWindowScrollSource {
    let target: WindowScrollTarget
    let width: Int
    let height: Int
    let pointPixelScale: Float
    private let displaySource: PinnedDisplayCapture
    private let nativeFrame: CGRect
    private let filterRect: CGRect

    init(target: WindowScrollTarget, displaySource: PinnedDisplayCapture) async throws {
        guard target.scope.display == displaySource.display else { throw DisplayCaptureError.changed }
        let resolved = try await Self.window(for: target, displaySource: displaySource)
        let filter = SCContentFilter(desktopIndependentWindow: resolved)
        let raster = try Self.raster(filter: filter, window: resolved, target: target)
        self.target = target
        self.displaySource = displaySource
        width = raster.width
        height = raster.height
        nativeFrame = resolved.frame
        pointPixelScale = filter.pointPixelScale
        filterRect = filter.contentRect
    }

    var controlAvoidance: CGRect {
        let bounds = target.scope.screenBounds
        let display = target.scope.display
        let frame = target.window.frame.intersection(bounds)
        let widthScale = display.pixels.width / bounds.width, heightScale = display.pixels.height / bounds.height
        return CGRect(x: (frame.minX - bounds.minX) * widthScale, y: (frame.minY - bounds.minY) * heightScale,
                      width: frame.width * widthScale, height: frame.height * heightScale)
    }

    func validateNativeTarget() async throws {
        _ = try await verifiedFilter()
    }

    func image(preview: Bool = false) async throws -> CGImage {
        let filter = try await verifiedFilter()
        let config = SCStreamConfiguration()
        let scale = preview ? min(1, 1_600 / Double(max(width, height))) : 1
        config.width = max(1, Int((Double(width) * scale).rounded()))
        config.height = max(1, Int((Double(height) * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        let frame = try await PinnedDisplayCapture.captureImage(contentFilter: filter, configuration: config)
        if target.coverage.displays.count > 1 { _ = try await verifiedFilter() }
        else { try target.validate() }
        guard frame.width == config.width, frame.height == config.height else { throw WindowScrollTarget.Failure.changed }
        return frame
    }

    private func verifiedFilter() async throws -> SCContentFilter {
        let window = try await Self.window(for: target, displaySource: displaySource)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let raster = try Self.raster(filter: filter, window: window, target: target)
        guard window.frame == nativeFrame, filter.pointPixelScale == pointPixelScale, filter.contentRect == filterRect,
              raster.width == width, raster.height == height else { throw WindowScrollTarget.Failure.changed }
        return filter
    }

    private static func window(for target: WindowScrollTarget, displaySource: PinnedDisplayCapture) async throws -> SCWindow {
        try target.validate()
        let expected = target.window.identity
        let eligible = try await displaySource.eligibleWindows()
        try target.validate()
        guard let window = eligible.first(where: { $0.1.id == expected.id && $0.1.ownerPID == expected.owner })?.0 else {
            throw WindowScrollTarget.Failure.changed
        }
        return window
    }

    private static func raster(filter: SCContentFilter, window: SCWindow, target: WindowScrollTarget) throws -> WindowScrollRaster {
        try WindowScrollRaster(filterRect: filter.contentRect, filterScale: CGFloat(filter.pointPixelScale),
                               nativeFrame: window.frame, selectedFrame: target.window.frame, spanningScales: target.coverage.spanningScales)
    }
}
