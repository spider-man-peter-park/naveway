import CoreGraphics
import Foundation

struct PanoramaOffset: Hashable {
    let x: Int
    let y: Int
}

struct ScrollComposite: Sendable {
    enum Update: Sendable { case unchanged, revisited, extended }

    private(set) var image: CGImage
    private let direction: ScrollDirection?
    private var previousFrame: CGRect
    private var canvas: CGRect
    private var covered: [CGRect]

    var initialFrameOrigin: CGPoint { CGPoint(x: -canvas.minX, y: -canvas.minY) }
    var hasExtended: Bool { previousFrame.size != canvas.size }

    init(_ first: CGImage, direction: ScrollDirection? = nil) throws {
        try ScrollStitch.validateFrame(width: first.width, height: first.height)
        image = first
        self.direction = direction
        canvas = CGRect(x: 0, y: 0, width: first.width, height: first.height)
        previousFrame = canvas
        covered = direction == nil ? [canvas] : []
    }

    mutating func append(_ next: CGImage) throws -> Update {
        guard let offset = try displacement(to: next) else { return .unchanged }
        let origin = CGPoint(x: previousFrame.minX + CGFloat(offset.x), y: previousFrame.minY + CGFloat(offset.y))
        return try place(next, at: origin, verifyReframedPixels: false)
    }

    mutating func reframe(_ next: CGImage, anchoredBy anchor: CGImage, delta: CGPoint) throws -> Update {
        if let direction {
            let sharesAxis = direction.isVertical ? delta.x == 0 && next.width == anchor.width
                : delta.y == 0 && next.height == anchor.height
            guard sharesAxis else { throw ScrollStitch.StitchError.size }
        }
        let drift = try displacement(to: anchor) ?? PanoramaOffset(x: 0, y: 0)
        let origin = CGPoint(x: previousFrame.minX + CGFloat(drift.x), y: previousFrame.minY + CGFloat(drift.y))
        let anchorFrame = CGRect(origin: origin, size: CGSize(width: anchor.width, height: anchor.height))
        try validatePriorPixels(in: anchorFrame, next: anchor, includePrevious: true)
        let reframedOrigin = CGPoint(x: origin.x + delta.x, y: origin.y + delta.y)
        let frame = CGRect(origin: reframedOrigin, size: CGSize(width: next.width, height: next.height))
        guard occupied.contains(where: { !$0.intersection(frame).isEmpty }) else { throw ScrollStitch.StitchError.overlap }
        return try place(next, at: reframedOrigin, verifyReframedPixels: true)
    }

    private var occupied: [CGRect] { direction == nil ? covered : [canvas] }

    private func displacement(to next: CGImage) throws -> PanoramaOffset? {
        // Compare against the pixels kept in the export. Small per-frame rounding errors
        // can otherwise accumulate when the source changes slowly during scrolling.
        let previous: CGImage
        if previousFrame == canvas {
            previous = image
        } else {
            let rect = previousFrame.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
            guard let saved = image.cropping(to: rect) else { throw ScrollStitch.StitchError.render }
            previous = saved
        }
        if let direction { return try ScrollStitch.axisOffset(previous: previous, next: next, direction: direction) }
        return try ScrollStitch.panoramaOffset(previous: previous, next: next)
    }

    private mutating func place(_ next: CGImage, at origin: CGPoint, verifyReframedPixels: Bool) throws -> Update {
        let frame = CGRect(origin: origin, size: CGSize(width: next.width, height: next.height))
        let expanded = canvas.union(frame)
        try ScrollStitch.validateFrame(width: Int(expanded.width), height: Int(expanded.height))

        try validatePriorPixels(in: frame, next: next, includePrevious: verifyReframedPixels)
        var additions = [frame]
        for region in occupied {
            additions = additions.flatMap { Self.subtract(region, from: $0) }
        }

        if !additions.isEmpty {
            guard let output = ScrollStitch.bitmap(width: Int(expanded.width), height: Int(expanded.height))
            else { throw ScrollStitch.StitchError.render }
            output.setBlendMode(.copy)
            output.interpolationQuality = .none
            output.clear(CGRect(origin: .zero, size: expanded.size))
            output.draw(image, in: Self.drawingRect(canvas, within: expanded))
            for area in additions {
                guard let part = next.cropping(to: area.offsetBy(dx: -frame.minX, dy: -frame.minY))
                else { throw ScrollStitch.StitchError.render }
                output.draw(part, in: Self.drawingRect(area, within: expanded))
            }
            guard let rendered = output.makeImage() else { throw ScrollStitch.StitchError.render }
            image = rendered
            canvas = expanded
            // Store disjoint coverage so each older pixel is verified at most once per frame.
            if direction == nil { covered.append(contentsOf: additions) }
        }
        previousFrame = frame
        return additions.isEmpty ? .revisited : .extended
    }

    private func validatePriorPixels(in frame: CGRect, next: CGImage, includePrevious: Bool) throws {
        for region in occupied {
            let overlap = frame.intersection(region)
            guard !overlap.isEmpty, includePrevious || !previousFrame.contains(overlap) else { continue }
            guard let kept = image.cropping(to: overlap.offsetBy(dx: -canvas.minX, dy: -canvas.minY)),
                  let revisited = next.cropping(to: overlap.offsetBy(dx: -frame.minX, dy: -frame.minY)) else {
                throw ScrollStitch.StitchError.render
            }
            guard try ScrollStitch.samePixels(kept, revisited, allowingRounding: true) else { throw ScrollStitch.StitchError.overlap }
        }
    }

    private static func drawingRect(_ area: CGRect, within canvas: CGRect) -> CGRect {
        CGRect(x: area.minX - canvas.minX, y: canvas.maxY - area.maxY,
               width: area.width, height: area.height)
    }

    private static func subtract(_ covered: CGRect, from region: CGRect) -> [CGRect] {
        let overlap = region.intersection(covered)
        guard !overlap.isNull, !overlap.isEmpty else { return [region] }
        return [
            CGRect(x: region.minX, y: region.minY, width: region.width, height: overlap.minY - region.minY),
            CGRect(x: region.minX, y: overlap.maxY, width: region.width, height: region.maxY - overlap.maxY),
            CGRect(x: region.minX, y: overlap.minY, width: overlap.minX - region.minX, height: overlap.height),
            CGRect(x: overlap.maxX, y: overlap.minY, width: region.maxX - overlap.maxX, height: overlap.height)
        ].filter { !$0.isEmpty }
    }
}
