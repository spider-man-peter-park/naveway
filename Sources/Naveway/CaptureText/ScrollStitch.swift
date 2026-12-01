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
        try validateFrame(width: combined.width, height: combined.height)
        let oldPixels = try Raster(previous)
        let newPixels = try Raster(next)
        let oldLines = oldPixels.lineHashes(direction)
        let newLines = newPixels.lineHashes(direction)
        guard let overlap = ScrollOverlap.length(oldLines, newLines),
              try oldPixels.matchesOverlap(newPixels, length: overlap, direction: direction) else {
            throw StitchError.overlap
        }
        let growth = oldLines.count - overlap
        let width = combined.width + (direction == .right ? growth : 0)
        let height = combined.height + (direction == .down ? growth : 0)
        try validateFrame(width: width, height: height)
        guard let context = bitmap(width: width, height: height) else { throw StitchError.render }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        let previousRect = CGRect(x: 0, y: direction == .down ? growth : 0,
                                  width: combined.width, height: combined.height)
        context.draw(combined, in: previousRect)

        let source = direction == .down
            ? CGRect(x: 0, y: overlap, width: next.width, height: growth)
            : CGRect(x: overlap, y: 0, width: growth, height: next.height)
        let destination = direction == .down
            ? CGRect(x: 0, y: 0, width: next.width, height: growth)
            : CGRect(x: combined.width, y: 0, width: growth, height: next.height)
        guard let strip = next.cropping(to: source) else { throw StitchError.render }
        context.draw(strip, in: destination)
        guard let result = context.makeImage() else { throw StitchError.render }
        return result
    }

    static func validateFrame(width: Int, height: Int) throws {
        guard width > 0, height > 0, width <= 30_000, height <= 30_000, width <= 50_000_000 / height else {
            throw StitchError.limit
        }
    }

    private struct Raster {
        let context: CGContext
        let data: UnsafeRawPointer
        let width: Int
        let height: Int

        init(_ image: CGImage) throws {
            try ScrollStitch.validateFrame(width: image.width, height: image.height)
            guard let bitmap = ScrollStitch.bitmap(width: image.width, height: image.height),
                  let data = bitmap.data else { throw StitchError.render }
            bitmap.setBlendMode(.copy)
            bitmap.interpolationQuality = .none
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            self.context = bitmap
            self.data = UnsafeRawPointer(data)
            width = image.width
            height = image.height
        }

        func lineHashes(_ direction: ScrollDirection) -> [UInt64] {
            let count = direction == .down ? height : width
            let cross = direction == .down ? width : height
            let stride = max(1, cross / 80)
            return (0..<count).map { line in
                var hash: UInt64 = 14695981039346656037
                for offset in Swift.stride(from: 0, to: cross, by: stride) {
                    let x = direction == .down ? offset : line
                    let y = direction == .down ? line : offset
                    let pixel = data + y * context.bytesPerRow + x * 4
                    for channel in 0..<4 {
                        hash = (hash ^ UInt64(pixel.load(fromByteOffset: channel, as: UInt8.self))) &* 1099511628211
                    }
                }
                return hash
            }
        }

        func matchesOverlap(_ next: Raster, length: Int, direction: ScrollDirection) throws -> Bool {
            let columns = direction == .down ? width : length
            let rows = direction == .down ? length : height
            let startX = direction == .right ? width - length : 0
            let startY = direction == .down ? height - length : 0
            for block in Swift.stride(from: 0, to: rows, by: 64) {
                try Task.checkCancellation()
                for row in block..<min(block + 64, rows) {
                    let oldRow = data + (startY + row) * context.bytesPerRow + startX * 4
                    let newRow = next.data + row * next.context.bytesPerRow
                    guard memcmp(oldRow, newRow, columns * 4) == 0 else { return false }
                }
            }
            return true
        }
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    enum StitchError: LocalizedError {
        case size, overlap, limit, render

        var errorDescription: String? {
            switch self {
            case .size: "Select a region with the same pixel dimensions as the previous frame."
            case .overlap: "No unique overlap. Retake the same viewport after scrolling about half a page."
            case .limit: "Scroll capture supports up to 50 million pixels and 30,000 pixels per edge. Save your current result or retry with a smaller region."
            case .render: "The frames could not be converted to a stitched image."
            }
        }
    }
}
