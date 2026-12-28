import CoreGraphics
import Foundation

struct ScrollRegionAdjustment: Sendable {
    let previous: CGRect
    let region: CGRect
    var sampleBounds: CGRect { previous.union(region) }

    init(previous: CGRect, region: CGRect, displayBounds: CGRect, direction: ScrollDirection?) throws {
        guard [previous, region].allSatisfy({ rect in
            rect.width >= 16 && rect.height >= 16 && rect == rect.integral && displayBounds.contains(rect)
        }) else { throw DisplayCaptureError.selection }
        guard !previous.intersection(region).isEmpty else { throw ScrollStitch.StitchError.overlap }
        if let direction {
            let sharesAxis = direction.isVertical ? previous.minX == region.minX && previous.width == region.width
                : previous.minY == region.minY && previous.height == region.height
            guard sharesAxis else { throw DisplayCaptureError.selection }
        }
        self.previous = previous
        self.region = region
        try ScrollStitch.validateFrame(width: Int(sampleBounds.width), height: Int(sampleBounds.height))
    }

    enum Failure: LocalizedError {
        case obscured, unmatched

        var errorDescription: String? {
            switch self {
            case .obscured: "The selection is obstructed. Bring the original window to the front and uncover the entire adjusted area, then try again."
            case .unmatched: "The content no longer matches. Restore the original view, scroll back to the last captured position, then try adjusting the edges again."
            }
        }
    }

    @MainActor
    func capture(_ accepted: ScrollComposite, sample: () async throws -> CGImage?) async throws -> (ScrollComposite, addedPixels: Bool) {
        func attempt() async throws -> (ScrollComposite, addedPixels: Bool) {
            try Task.checkCancellation()
            guard let raster = try await sample() else { throw Failure.obscured }
            try Task.checkCancellation()
            let work = Task.detached(priority: .userInitiated) {
                try apply(to: accepted, sampling: raster)
            }
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            try Task.checkCancellation()
            return result
        }

        do {
            return try await attempt()
        } catch ScrollStitch.StitchError.overlap {
            // A redraw can straddle the first read. Recheck the pinned source once
            // and compare against the original composite with the same pixel rules.
            try await Task.sleep(for: .milliseconds(180))
            do { return try await attempt() }
            catch ScrollStitch.StitchError.overlap { throw Failure.unmatched }
        }
    }

    func apply(to accepted: ScrollComposite, sampling raster: CGImage) throws -> (ScrollComposite, addedPixels: Bool) {
        let bounds = sampleBounds
        guard raster.width == Int(bounds.width), raster.height == Int(bounds.height) else { throw ScrollStitch.StitchError.size }
        guard let anchor = raster.cropping(to: previous.offsetBy(dx: -bounds.minX, dy: -bounds.minY)),
              let resized = raster.cropping(to: region.offsetBy(dx: -bounds.minX, dy: -bounds.minY)) else {
            throw ScrollStitch.StitchError.render
        }
        var updated = accepted
        let delta = CGPoint(x: region.minX - previous.minX, y: region.minY - previous.minY)
        let change = try updated.reframe(resized, anchoredBy: anchor, delta: delta)
        return (updated, change == .extended)
    }
}

enum ScrollRegionEdge: CaseIterable {
    case top, bottom, left, right

    static func adjustable(direction: ScrollDirection?) -> [Self] {
        guard let direction else { return allCases }
        return direction.isVertical ? [.top, .bottom] : [.left, .right]
    }

    var isHorizontal: Bool { self == .top || self == .bottom }
    var outwardStep: CGFloat { self == .top || self == .left ? -1 : 1 }

    func position(in rect: CGRect) -> CGPoint {
        switch self {
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        }
    }

    func coordinate(_ point: CGPoint) -> CGFloat { isHorizontal ? point.y : point.x }

    func hitArea(in rect: CGRect) -> CGRect {
        let point = position(in: rect)
        return isHorizontal ? CGRect(x: rect.minX - 8, y: point.y - 8, width: rect.width + 16, height: 16)
            : CGRect(x: point.x - 8, y: rect.minY - 8, width: 16, height: rect.height + 16)
    }

    func move(to coordinate: CGFloat, in rect: CGRect, bounds: CGRect, anchor: CGRect) -> CGRect {
        let point = coordinate.rounded()
        switch self {
        case .top:
            let edge = max(bounds.minY, min(point, rect.maxY - 16, anchor.maxY - 1))
            return CGRect(x: rect.minX, y: edge, width: rect.width, height: rect.maxY - edge)
        case .bottom:
            let edge = min(bounds.maxY, max(point, rect.minY + 16, anchor.minY + 1))
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: edge - rect.minY)
        case .left:
            let edge = max(bounds.minX, min(point, rect.maxX - 16, anchor.maxX - 1))
            return CGRect(x: edge, y: rect.minY, width: rect.maxX - edge, height: rect.height)
        case .right:
            let edge = min(bounds.maxX, max(point, rect.minX + 16, anchor.minX + 1))
            return CGRect(x: rect.minX, y: rect.minY, width: edge - rect.minX, height: rect.height)
        }
    }
}
