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
    static func samePixels(_ lhs: CGImage, _ rhs: CGImage) throws -> Bool {
        guard lhs.width == rhs.width, lhs.height == rhs.height else { return false }
        try validateFrame(width: lhs.width, height: lhs.height)
        return try Raster(lhs).matches(Raster(rhs), offset: PanoramaOffset(x: 0, y: 0))
    }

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

    static func panoramaOffset(previous: CGImage, next: CGImage) throws -> PanoramaOffset? {
        guard previous.width == next.width, previous.height == next.height else { throw StitchError.size }
        let old = try Raster(previous)
        let new = try Raster(next)
        let zero = PanoramaOffset(x: 0, y: 0)
        if try old.matches(new, offset: zero) { return nil }
        guard old.width >= 24, old.height >= 24 else { throw StitchError.size }

        let radius = 3
        let anchors = new.anchors(radius: radius)
        guard !anchors.isEmpty else { throw StitchError.overlap }
        var candidates: [PanoramaOffset: Int] = [:]
        let minOverlapX = max(12, old.width / 4)
        let minOverlapY = max(12, old.height / 4)
        for y in radius..<(old.height - radius) {
            if y.isMultiple(of: 16) { try Task.checkCancellation() }
            for x in radius..<(old.width - radius) {
                guard let group = anchors[old.pixel(x, y)] else { continue }
                let signature = old.signature(x: x, y: y, radius: radius)
                for anchor in group where signature == anchor.signature {
                    let offset = PanoramaOffset(x: x - anchor.x, y: y - anchor.y)
                    guard offset != zero, old.width - abs(offset.x) >= minOverlapX,
                          old.height - abs(offset.y) >= minOverlapY else { continue }
                    candidates[offset, default: 0] += 1
                }
                guard candidates.count <= 2_048 else { throw StitchError.overlap }
            }
        }

        var match: PanoramaOffset?
        for (offset, votes) in candidates where votes >= 2 {
            guard try old.matches(new, offset: offset) else { continue }
            guard match == nil else { throw StitchError.overlap }
            match = offset
        }
        guard let match else { throw StitchError.overlap }
        return match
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
            let offset = PanoramaOffset(x: direction == .right ? width - length : 0,
                                        y: direction == .down ? height - length : 0)
            return try matches(next, offset: offset)
        }

        func matches(_ next: Raster, offset: PanoramaOffset) throws -> Bool {
            let columns = width - abs(offset.x)
            let rows = height - abs(offset.y)
            let oldX = max(0, offset.x)
            let oldY = max(0, offset.y)
            let newX = max(0, -offset.x)
            let newY = max(0, -offset.y)
            for block in Swift.stride(from: 0, to: rows, by: 64) {
                try Task.checkCancellation()
                for row in block..<min(block + 64, rows) {
                    let oldRow = data + (oldY + row) * context.bytesPerRow + oldX * 4
                    let newRow = next.data + (newY + row) * next.context.bytesPerRow + newX * 4
                    guard memcmp(oldRow, newRow, columns * 4) == 0 else { return false }
                }
            }
            return true
        }

        struct Anchor {
            let x: Int
            let y: Int
            let signature: [UInt32]
        }

        func pixel(_ x: Int, _ y: Int) -> UInt32 {
            data.load(fromByteOffset: y * context.bytesPerRow + x * 4, as: UInt32.self)
        }

        func signature(x: Int, y: Int, radius: Int) -> [UInt32] {
            [pixel(x - radius, y - radius), pixel(x + radius, y - radius),
             pixel(x - radius, y + radius), pixel(x + radius, y + radius),
             pixel(x + radius, y), pixel(x, y + radius)]
        }

        func anchors(radius: Int) -> [UInt32: [Anchor]] {
            let stepX = max(1, width / 12)
            let stepY = max(1, height / 12)
            var result: [UInt32: [Anchor]] = [:]
            for y in Swift.stride(from: radius, to: height - radius, by: stepY) {
                for x in Swift.stride(from: radius, to: width - radius, by: stepX) {
                    let key = pixel(x, y)
                    let samples = signature(x: x, y: y, radius: radius)
                    guard samples.contains(where: { $0 != key }) else { continue }
                    result[key, default: []].append(Anchor(x: x, y: y, signature: samples))
                }
            }
            return result
        }
    }

    static func bitmap(width: Int, height: Int) -> CGContext? {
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
