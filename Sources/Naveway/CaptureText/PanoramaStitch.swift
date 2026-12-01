import CoreGraphics
import Foundation

struct PanoramaOffset: Hashable {
    let x: Int
    let y: Int
}

struct PanoramaStitch: Sendable {
    private(set) var image: CGImage
    private var previous: CGImage
    private var previousOrigin = CGPoint.zero
    private var canvas: CGRect
    private var covered: [CGRect]

    init(_ first: CGImage) throws {
        try ScrollStitch.validateFrame(width: first.width, height: first.height)
        image = first
        previous = first
        canvas = CGRect(x: 0, y: 0, width: first.width, height: first.height)
        covered = [canvas]
    }

    /// Returns false when the viewport has not moved.
    mutating func append(_ next: CGImage) throws -> Bool {
        guard let offset = try ScrollStitch.panoramaOffset(previous: previous, next: next) else { return false }
        let origin = CGPoint(x: previousOrigin.x + CGFloat(offset.x), y: previousOrigin.y + CGFloat(offset.y))
        let frame = CGRect(origin: origin, size: CGSize(width: next.width, height: next.height))
        let expanded = canvas.union(frame)
        try ScrollStitch.validateFrame(width: Int(expanded.width), height: Int(expanded.height))

        var additions = [frame]
        for region in covered {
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
        }
        canvas = expanded
        covered.append(frame)
        previous = next
        previousOrigin = origin
        return true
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
