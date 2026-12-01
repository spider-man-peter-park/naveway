import AppKit
import CoreGraphics

enum ScrollDirection: String, CaseIterable, Identifiable, Sendable {
    case down = "Down"
    case right = "Right"

    var id: Self { self }
}

enum ScrollOverlap {
    static func length(_ previous: [UInt64], _ next: [UInt64]) -> Int? {
        let count = previous.count
        guard count == next.count, count >= 16, previous != next else { return nil }
        let minOverlap = max(8, count / 4)
        let minShift = max(2, count / 100)
        let maxOverlap = count - minShift
        guard maxOverlap >= minOverlap else { return nil }
        var match: Int?
        for length in minOverlap...maxOverlap where previous[count - length] == next[0] {
            let suffix = previous.suffix(length)
            guard suffix.elementsEqual(next.prefix(length)) else { continue }
            guard Set(suffix).count >= 4, match == nil else { return nil }
            match = length
        }
        return match
    }
}

enum ScrollStitch {
    static func append(combined: CGImage, previous: CGImage, next: CGImage, direction: ScrollDirection) throws -> CGImage {
        guard previous.width == next.width, previous.height == next.height else { throw StitchError.size }
        let oldLines = try lineHashes(previous, direction: direction)
        let newLines = try lineHashes(next, direction: direction)
        guard let overlap = ScrollOverlap.length(oldLines, newLines) else { throw StitchError.overlap }
        let growth = oldLines.count - overlap
        let width = combined.width + (direction == .right ? growth : 0)
        let height = combined.height + (direction == .down ? growth : 0)
        guard width <= 30_000, height <= 30_000, width * height <= 50_000_000 else { throw StitchError.limit }
        guard let context = bitmap(width: width, height: height) else { throw StitchError.render }
        let previousRect = CGRect(x: 0, y: direction == .down ? growth : 0,
                                  width: combined.width, height: combined.height)
        context.draw(combined, in: previousRect)
        let nextRect = CGRect(x: direction == .right ? width - next.width : 0,
                              y: 0, width: next.width, height: next.height)
        context.draw(next, in: nextRect)
        guard let result = context.makeImage() else { throw StitchError.render }
        return result
    }

    private static func lineHashes(_ image: CGImage, direction: ScrollDirection) throws -> [UInt64] {
        guard image.width <= 30_000, image.height <= 30_000, image.width * image.height <= 50_000_000 else {
            throw StitchError.limit
        }
        guard let context = bitmap(width: image.width, height: image.height), let data = context.data else {
            throw StitchError.render
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let count = direction == .down ? image.height : image.width
        let cross = direction == .down ? image.width : image.height
        let stride = max(1, cross / 80)
        return (0..<count).map { line in
            var hash: UInt64 = 14695981039346656037
            for offset in Swift.stride(from: 0, to: cross, by: stride) {
                let x = direction == .down ? offset : line
                let y = direction == .down ? line : offset
                let index = y * context.bytesPerRow + x * 4
                for channel in 0..<3 {
                    hash = (hash ^ UInt64(pixels[index + channel])) &* 1099511628211
                }
            }
            return hash
        }
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    enum StitchError: LocalizedError {
        case size, overlap, limit, render

        var errorDescription: String? {
            switch self {
            case .size: "Select a region with the same pixel dimensions as the previous frame."
            case .overlap: "No unique overlap. Retake the same viewport after scrolling about half a page."
            case .limit: "The stitched image would exceed the size limit. Save the current image first."
            case .render: "The frames could not be converted to a stitched image."
            }
        }
    }
}
