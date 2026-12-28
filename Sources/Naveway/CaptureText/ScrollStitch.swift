import AppKit
import CoreGraphics

enum ScrollDirection: String, CaseIterable, Identifiable, Sendable {
    case down = "Down"
    case right = "Right"
    case up = "Upward"
    case left = "Leftward"

    var id: Self { self }
    var isVertical: Bool { self == .down || self == .up }
    var prepends: Bool { self == .up || self == .left }

    var opposite: Self {
        switch self {
        case .down: .up
        case .right: .left
        case .up: .down
        case .left: .right
        }
    }
}

enum ScrollOverlap {
    static func length(_ previous: [UInt64], _ next: [UInt64]) throws -> Int? {
        guard let range = lengths(previous, next) else { return nil }
        try Task.checkCancellation()
        // Match the longest suffix against prefixes of the new viewport in linear time.
        // A direct comparison of every length repeatedly scans the same blank margins.
        var distinct = Set<UInt64>()
        guard let fourth = next.indices.first(where: { index in
            distinct.insert(next[index])
            return distinct.count == 4
        }) else { return nil }
        let minimum = max(range.lowerBound, fourth + 1)
        var prefix = [Int](repeating: 0, count: next.count)
        func advance(_ length: Int, with line: UInt64) -> Int {
            var matched = length
            while matched > 0, line != next[matched] { matched = prefix[matched - 1] }
            return line == next[matched] ? matched + 1 : matched
        }
        for index in 1..<next.count {
            prefix[index] = advance(prefix[index - 1], with: next[index])
        }
        var matched = 0
        for line in previous.suffix(range.upperBound) {
            matched = advance(matched, with: line)
        }
        guard matched >= minimum else { return nil }
        // The longest proper border is also a suffix of the prior viewport.
        guard prefix[matched - 1] < minimum else { throw ScrollStitch.StitchError.overlap }
        return matched
    }

    static func candidates(_ previous: [UInt64], _ next: [UInt64], matchingSamples: (Int) -> Bool) throws -> [Int] {
        guard let range = lengths(previous, next) else { return [] }
        var candidates: [Int] = []
        for length in range {
            if length.isMultiple(of: 64) { try Task.checkCancellation() }
            guard matchingSamples(length) else { continue }
            let sampleCount = min(24, length)
            let distinct = Set((0..<sampleCount).map { next[$0 * (length - 1) / (sampleCount - 1)] })
            guard distinct.count >= 4 else { continue }
            candidates.append(length)
            // Bound full-raster comparisons on repetitive content.
            if candidates.count > 8 { throw ScrollStitch.StitchError.overlap }
        }
        return candidates
    }

    private static func lengths(_ previous: [UInt64], _ next: [UInt64]) -> ClosedRange<Int>? {
        let count = previous.count
        guard count == next.count, count >= 16, previous != next else { return nil }
        return max(8, count / 4)...(count - 1)
    }
}

enum ScrollStitch {
    static func samePixels(_ lhs: CGImage, _ rhs: CGImage, allowingRounding: Bool = false) throws -> Bool {
        guard lhs.width == rhs.width, lhs.height == rhs.height else { return false }
        return try Raster(lhs).matches(Raster(rhs), offset: PanoramaOffset(x: 0, y: 0), allowingRounding: allowingRounding)
    }

    static func axisOffset(previous: CGImage, next: CGImage, direction: ScrollDirection) throws -> PanoramaOffset? {
        guard previous.width == next.width, previous.height == next.height else { throw StitchError.size }
        let oldPixels = try Raster(previous)
        let newPixels = try Raster(next)
        let zero = PanoramaOffset(x: 0, y: 0)
        if try oldPixels.matches(newPixels, offset: zero) { return nil }

        let cross = direction.isVertical ? previous.width : previous.height
        let count = direction.isVertical ? previous.height : previous.width
        func displacement(overlap: Int, toward candidate: ScrollDirection) -> PanoramaOffset {
            let shift = (count - overlap) * (candidate.prepends ? -1 : 1)
            return candidate.isVertical ? PanoramaOffset(x: 0, y: shift) : PanoramaOffset(x: shift, y: 0)
        }
        func uniqueOffset(_ oldLines: [UInt64], _ newLines: [UInt64], allowingRounding: Bool = false, feature: Int? = nil) throws -> PanoramaOffset? {
            var offset: PanoramaOffset?
            for candidate in [direction, direction.opposite] {
                let (leading, trailing) = candidate.prepends ? (newLines, oldLines) : (oldLines, newLines)
                let overlaps: [Int]
                if allowingRounding {
                    overlaps = try ScrollOverlap.candidates(leading, trailing) { overlap in
                        let shift = displacement(overlap: overlap, toward: candidate)
                        return oldPixels.samplesMatch(newPixels, offset: shift, feature: feature)
                    }
                } else {
                    overlaps = try ScrollOverlap.length(leading, trailing).map { [$0] } ?? []
                }
                for overlap in overlaps {
                    let possible = displacement(overlap: overlap, toward: candidate)
                    guard try oldPixels.matches(newPixels, offset: possible, allowingRounding: allowingRounding) else { continue }
                    guard offset == nil else { throw StitchError.overlap }
                    offset = possible
                }
            }
            return offset
        }
        let step = max(1, cross / 80)
        if step > 1 {
            let oldSample = try oldPixels.lineHashes(direction, step: step)
            let newSample = try newPixels.lineHashes(direction, step: step)
            do {
                if let exact = try uniqueOffset(oldSample, newSample) { return exact }
            } catch StitchError.overlap {
                // A narrow index column between samples may disambiguate repeated rows.
            }
        }
        let oldLines = try oldPixels.lineHashes(direction, step: 1)
        let newLines = try newPixels.lineHashes(direction, step: 1)
        if let exact = try uniqueOffset(oldLines, newLines) { return exact }
        if try oldPixels.matches(newPixels, offset: zero, allowingRounding: true) { return nil }
        let feature = try oldPixels.movingFeature(comparedTo: newPixels, vertical: direction.isVertical)
        guard let rounded = try uniqueOffset(oldLines, newLines, allowingRounding: true, feature: feature) else { throw StitchError.overlap }
        return rounded
    }

    static func panoramaOffset(previous: CGImage, next: CGImage) throws -> PanoramaOffset? {
        guard previous.width == next.width, previous.height == next.height else { throw StitchError.size }
        let old = try Raster(previous)
        let new = try Raster(next)
        let zero = PanoramaOffset(x: 0, y: 0)
        if try old.matches(new, offset: zero, allowingRounding: true) { return nil }
        guard old.width >= 16, old.height >= 16 else { throw StitchError.size }

        let radius = 3
        let anchors = try new.anchors(radius: radius)
        guard !anchors.isEmpty else { throw StitchError.overlap }
        var candidates: [PanoramaOffset: Int] = [:]
        let minOverlapX = max(12, old.width / 4)
        let minOverlapY = max(12, old.height / 4)
        for y in radius..<(old.height - radius) {
            if y.isMultiple(of: 16) { try Task.checkCancellation() }
            for x in radius..<(old.width - radius) {
                let key = old.pixel(x, y)
                guard old.isCorner(x, y, key), let group = anchors[key] else { continue }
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
            // Votes only propose a shift. Verify every pixel and reject a second plausible placement.
            guard old.samplesMatch(new, offset: offset),
                  try old.matches(new, offset: offset, allowingRounding: true) else { continue }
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

    static func thumbnail(of image: CGImage) -> CGImage? {
        let scale = min(1, 320 / Double(image.width), 208 / Double(image.height))
        if scale == 1 { return image }
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let context = bitmap(width: width, height: height) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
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

        func lineHashes(_ direction: ScrollDirection, step: Int) throws -> [UInt64] {
            let vertical = direction.isVertical
            let seed: UInt64 = 14695981039346656037
            var hashes = [UInt64](repeating: seed, count: vertical ? height : width)
            // Read in memory order even for horizontal scrolling.
            let yStep = vertical ? 1 : step
            for y in Swift.stride(from: 0, to: height, by: yStep) {
                if (y / yStep).isMultiple(of: 64) { try Task.checkCancellation() }
                let row = (data + y * context.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                if vertical {
                    var hash = seed
                    for x in Swift.stride(from: 0, to: width, by: step) {
                        hash = (hash ^ UInt64(row[x])) &* 1099511628211
                    }
                    hashes[y] = hash
                } else {
                    for x in 0..<width { hashes[x] = (hashes[x] ^ UInt64(row[x])) &* 1099511628211 }
                }
            }
            return hashes
        }

        // Include a moving feature in the coarse scan so a thin trace between grid
        // samples can distinguish shifts before the full comparison limit is reached.
        func movingFeature(comparedTo next: Raster, vertical: Bool) throws -> Int? {
            for y in 0..<height {
                if y.isMultiple(of: 64) { try Task.checkCancellation() }
                let oldRow = data + y * context.bytesPerRow
                let newRow = next.data + y * next.context.bytesPerRow
                guard memcmp(oldRow, newRow, width * 4) != 0 else { continue }
                for x in 0..<width where pixel(x, y) != next.pixel(x, y) {
                    let old = (oldRow + 4 * x).assumingMemoryBound(to: UInt8.self)
                    let new = (newRow + 4 * x).assumingMemoryBound(to: UInt8.self)
                    if !Self.matchesRoundedPixel(old, new) { return vertical ? x : y }
                }
            }
            return nil
        }

        func samplesMatch(_ next: Raster, offset: PanoramaOffset, feature: Int? = nil) -> Bool {
            let columns = width - abs(offset.x)
            let rows = height - abs(offset.y)
            let sampleRows = min(16, rows)
            let sampleColumns = min(16, columns)
            let rowsBetweenSamples = max(1, sampleRows - 1)
            let columnsBetweenSamples = max(1, sampleColumns - 1)
            let oldStart = data + max(0, offset.y) * context.bytesPerRow + max(0, offset.x) * 4
            let newStart = next.data + max(0, -offset.y) * next.context.bytesPerRow + max(0, -offset.x) * 4
            if let feature {
                let vertical = offset.x == 0
                let length = vertical ? rows : columns
                let count = min(16, length)
                for index in 0..<count {
                    let along = index * (length - 1) / max(1, count - 1)
                    let x = vertical ? feature : along
                    let y = vertical ? along : feature
                    let old = oldStart + y * context.bytesPerRow + 4 * x
                    let new = newStart + y * next.context.bytesPerRow + 4 * x
                    guard Self.matchesRoundedPixel(old.assumingMemoryBound(to: UInt8.self),
                                                   new.assumingMemoryBound(to: UInt8.self)) else { return false }
                }
            }
            // Sampling can overrepresent antialiasing. The full pass enforces the tighter pixel budget.
            var remainingDifferences = max(1, sampleRows * sampleColumns / 4)
            for index in 0..<sampleRows {
                let row = index * (rows - 1) / rowsBetweenSamples
                let oldRow = oldStart + row * context.bytesPerRow
                let newRow = newStart + row * next.context.bytesPerRow
                let oldBytes = oldRow.assumingMemoryBound(to: UInt8.self)
                let newBytes = newRow.assumingMemoryBound(to: UInt8.self)
                for column in 0..<sampleColumns {
                    let byte = 4 * (column * (columns - 1) / columnsBetweenSamples)
                    guard oldRow.load(fromByteOffset: byte, as: UInt32.self) != newRow.load(fromByteOffset: byte, as: UInt32.self) else { continue }
                    guard remainingDifferences > 0, Self.matchesRoundedPixel(oldBytes + byte, newBytes + byte) else { return false }
                    remainingDifferences -= 1
                }
            }
            return true
        }

        func matches(_ next: Raster, offset: PanoramaOffset, allowingRounding: Bool = false) throws -> Bool {
            let columns = width - abs(offset.x)
            let rows = height - abs(offset.y)
            let oldX = max(0, offset.x)
            let oldY = max(0, offset.y)
            let newX = max(0, -offset.x)
            let newY = max(0, -offset.y)
            // Native captures can round a small fraction of RGB values between frames.
            var remainingDifferences = allowingRounding ? max(1, columns * rows / 50) : 0
            for block in Swift.stride(from: 0, to: rows, by: 64) {
                try Task.checkCancellation()
                for row in block..<min(block + 64, rows) {
                    let oldRow = data + (oldY + row) * context.bytesPerRow + oldX * 4
                    let newRow = next.data + (newY + row) * next.context.bytesPerRow + newX * 4
                    guard memcmp(oldRow, newRow, columns * 4) != 0 else { continue }
                    guard remainingDifferences > 0 else { return false }
                    let oldBytes = oldRow.assumingMemoryBound(to: UInt8.self)
                    let newBytes = newRow.assumingMemoryBound(to: UInt8.self)
                    for byte in Swift.stride(from: 0, to: columns * 4, by: 4) {
                        guard oldRow.load(fromByteOffset: byte, as: UInt32.self) != newRow.load(fromByteOffset: byte, as: UInt32.self) else { continue }
                        guard remainingDifferences > 0, Self.matchesRoundedPixel(oldBytes + byte, newBytes + byte) else { return false }
                        remainingDifferences -= 1
                    }
                }
            }
            return true
        }

        private static func matchesRoundedPixel(_ old: UnsafePointer<UInt8>, _ new: UnsafePointer<UInt8>) -> Bool {
            old[3] == new[3] && abs(Int(old[0]) - Int(new[0])) <= 8
                && abs(Int(old[1]) - Int(new[1])) <= 8 && abs(Int(old[2]) - Int(new[2])) <= 8
        }

        struct Anchor {
            let x: Int
            let y: Int
            let signature: UInt64
        }

        func pixel(_ x: Int, _ y: Int) -> UInt32 {
            data.load(fromByteOffset: y * context.bytesPerRow + x * 4, as: UInt32.self)
        }

        func isCorner(_ x: Int, _ y: Int, _ center: UInt32) -> Bool {
            center != pixel(x - 1, y) && center != pixel(x, y - 1)
        }

        func signature(x: Int, y: Int, radius: Int) -> UInt64 {
            var hash: UInt64 = 14695981039346656037
            for row in (y - radius)...(y + radius) {
                for column in (x - radius)...(x + radius) {
                    hash = (hash ^ UInt64(pixel(column, row))) &* 1099511628211
                }
            }
            return hash
        }

        func anchors(radius: Int) throws -> [UInt32: [Anchor]] {
            let stepX = max(1, width / 12)
            let stepY = max(1, height / 12)
            var result: [UInt32: [Anchor]] = [:]
            // Corners constrain both axes. Blank margins and long table rules cannot locate a viewport.
            for top in Swift.stride(from: radius, to: height - radius, by: stepY) {
                try Task.checkCancellation()
                for left in Swift.stride(from: radius, to: width - radius, by: stepX) {
                    search: for y in top..<min(height - radius, top + stepY) {
                        for x in left..<min(width - radius, left + stepX) {
                            let key = pixel(x, y)
                            guard isCorner(x, y, key) else { continue }
                            let hash = signature(x: x, y: y, radius: radius)
                            result[key, default: []].append(Anchor(x: x, y: y, signature: hash))
                            break search
                        }
                    }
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
