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
    private static func distinctLines(in lines: [UInt64]) -> [Int]? {
        var seen = Set<UInt64>()
        var indices: [Int] = []
        for index in lines.indices where seen.insert(lines[index]).inserted {
            indices.append(index)
            if indices.count == 4 { return indices }
        }
        return nil
    }

    static func length(_ previous: [UInt64], _ next: [UInt64]) throws -> Int? {
        guard let range = lengths(previous, next) else { return nil }
        try Task.checkCancellation()
        // Match the longest suffix against prefixes of the new viewport in linear time.
        // A direct comparison of every length repeatedly scans the same blank margins.
        guard let fourth = distinctLines(in: next)?.last else { return nil }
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

    static func candidates(_ previous: [UInt64], _ next: [UInt64],
                           matchingSamples: (Int, [Int]) -> Bool) throws -> [Int] {
        guard let range = lengths(previous, next), let lines = distinctLines(in: next),
              let fourth = lines.last else { return [] }
        var candidates: [Int] = []
        // Each line spans the same number of pixels, even when scrolling
        // horizontally. Keep the eight-frame ceiling without charging a
        // full frame for each short overlap on a repetitive page.
        var remainingLines = 8 * previous.count
        // Equally spaced samples can all hit the empty gaps between table rules.
        // Require the same four distinct lines as the exact comparison and check
        // their actual positions before spending the full-raster comparison budget.
        for length in range where length > fourth {
            if length.isMultiple(of: 64) { try Task.checkCancellation() }
            guard matchingSamples(length, lines) else { continue }
            guard length <= remainingLines else { throw ScrollStitch.StitchError.overlap }
            remainingLines -= length
            candidates.append(length)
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
        func exactOffset(_ oldLines: [UInt64], _ newLines: [UInt64]) throws -> PanoramaOffset? {
            var found: PanoramaOffset?
            for candidate in [direction, direction.opposite] {
                let (leading, trailing) = candidate.prepends ? (newLines, oldLines) : (oldLines, newLines)
                guard let overlap = try ScrollOverlap.length(leading, trailing) else { continue }
                let possible = displacement(overlap: overlap, toward: candidate)
                guard try oldPixels.matches(newPixels, offset: possible) else { continue }
                guard found == nil else { throw StitchError.overlap }
                found = possible
            }
            return found
        }
        func verifiedOffset(_ oldLines: [UInt64], _ newLines: [UInt64], exact: PanoramaOffset?) throws -> PanoramaOffset {
            // A short, exact match on repeated rules can hide the actual longer
            // overlap when a few pixels were rounded differently between frames.
            let exactLength = exact.map { count - abs($0.x) - abs($0.y) } ?? 0
            if let exact, exactLength == count - 1 { return exact }
            let feature = try oldPixels.movingFeature(comparedTo: newPixels, vertical: direction.isVertical)
            var found = exact
            var damagedLength = 0
            for candidate in [direction, direction.opposite] {
                let (leading, trailing) = candidate.prepends ? (newLines, oldLines) : (oldLines, newLines)
                let raster = candidate.prepends ? oldPixels : newPixels
                let transitions = feature.map { raster.transitions(along: $0, vertical: direction.isVertical) } ?? []
                let overlaps = try ScrollOverlap.candidates(leading, trailing) { overlap, lines in
                    guard overlap > exactLength else { return false }
                    let shift = displacement(overlap: overlap, toward: candidate)
                    return oldPixels.samplesMatch(newPixels, offset: shift, feature: feature, lines: lines, transitions: transitions)
                }
                for overlap in overlaps {
                    let possible = displacement(overlap: overlap, toward: candidate)
                    switch try oldPixels.comparison(newPixels, offset: possible, allowingRounding: true,
                                                    detectDamage: true) {
                    case .different: continue
                    case .damaged:
                        damagedLength = max(damagedLength, overlap)
                    case .match:
                        guard found == nil else { throw StitchError.overlap }
                        found = possible
                    }
                }
            }
            // If one changed pixel masks an equally long or longer alignment,
            // don't silently stitch a similar trace in the opposite direction.
            guard let found, count - abs(found.x) - abs(found.y) > damagedLength else { throw StitchError.overlap }
            return found
        }
        let step = max(1, cross / 80)
        if step > 1 {
            let oldSample = try oldPixels.lineHashes(direction, step: step)
            let newSample = try newPixels.lineHashes(direction, step: step)
            do {
                if let exact = try exactOffset(oldSample, newSample) {
                    return try verifiedOffset(oldSample, newSample, exact: exact)
                }
            } catch StitchError.overlap {
                // A narrow index column between samples may disambiguate repeated rows.
            }
        }
        let oldLines = try oldPixels.lineHashes(direction, step: 1)
        let newLines = try newPixels.lineHashes(direction, step: 1)
        let exact = try exactOffset(oldLines, newLines)
        if exact == nil, try oldPixels.matches(newPixels, offset: zero, allowingRounding: true) { return nil }
        return try verifiedOffset(oldLines, newLines, exact: exact)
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
        var cellDetails: [Raster.Anchor]?
        var rejected: RejectedOffsets?
        let candidateLimit = 2_048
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
                    if rejected?.contains(offset) == true { continue }
                    candidates[offset, default: 0] += 1
                }
                if candidates.count > candidateLimit {
                    // Identical table intersections can fill the vote table long
                    // before we reach the unique cells. Uniform samples may all
                    // land on rules, so also check a small continuous patch.
                    try Task.checkCancellation()
                    let prior = candidates
                    if cellDetails == nil {
                        candidates = try candidates.filter {
                            try old.matches(new, offset: $0.key, allowingRounding: true, centerOnly: true)
                                && old.samplesMatch(new, offset: $0.key)
                        }
                        // Sparse marks may miss both the center and the sampling grid. Look past
                        // repeating intersections once, then test those marks on each overflow.
                        if candidates.count > candidateLimit / 2 {
                            let groups = Dictionary(grouping: anchors.values.joined(), by: \.signature)
                            let common = Set(groups.compactMap { $0.value.count > 1 ? $0.key : nil })
                            cellDetails = try new.anchors(radius: radius, excluding: common).values.flatMap { $0 }
                        }
                    }
                    if let cellDetails {
                        candidates = candidates.filter {
                            old.matchesDetails(new, offset: $0.key, at: cellDetails, radius: radius)
                        }
                    }
                    // Bound repeated scans when the page itself is periodic.
                    guard candidates.count <= candidateLimit / 2 else { throw StitchError.overlap }
                    if rejected == nil {
                        rejected = RejectedOffsets(maxX: old.width - minOverlapX, maxY: old.height - minOverlapY)
                    }
                    for offset in prior.keys where candidates[offset] == nil { rejected?.insert(offset) }
                }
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

    // Repeated grid corners propose the same rejected shifts thousands of times.
    // Allocate one bit per possible shift only on overflow and only for this frame pair.
    private struct RejectedOffsets {
        private let span: Int
        private let center: Int
        private var bits: [UInt64]

        init(maxX: Int, maxY: Int) {
            span = 2 * maxX + 1
            center = span * maxY + maxX
            bits = Array(repeating: 0, count: (span * (2 * maxY + 1) + 63) / 64)
        }

        private func index(_ offset: PanoramaOffset) -> Int {
            center + offset.y * span + offset.x
        }

        func contains(_ offset: PanoramaOffset) -> Bool {
            let bit = index(offset)
            return bits[bit / 64] & (1 << (bit % 64)) != 0
        }

        mutating func insert(_ offset: PanoramaOffset) {
            let bit = index(offset)
            bits[bit / 64] |= 1 << (bit % 64)
        }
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

        // A run of tinted background pixels can use up the distinct hashes
        // before the first visible rule. Also sample actual color transitions.
        func transitions(along feature: Int, vertical: Bool) -> [Int] {
            let step = vertical ? context.bytesPerRow : 4
            let start = data + feature * (vertical ? 4 : context.bytesPerRow)
            var result: [Int] = []
            for line in 1..<(vertical ? height : width) {
                let p = (start + line * step).assumingMemoryBound(to: UInt8.self)
                if !Self.matchesRoundedPixel(p, p - step) {
                    result.append(line)
                    if result.count == 16 { break }
                }
            }
            return result
        }

        func samplesMatch(_ next: Raster, offset: PanoramaOffset, feature: Int? = nil,
                          lines: [Int] = [], transitions: [Int] = []) -> Bool {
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
                func agrees(_ along: Int) -> Bool {
                    let x = vertical ? feature : along
                    let y = vertical ? along : feature
                    let old = oldStart + y * context.bytesPerRow + 4 * x
                    let new = newStart + y * next.context.bytesPerRow + 4 * x
                    return Self.matchesRoundedPixel(old.assumingMemoryBound(to: UInt8.self),
                                                    new.assumingMemoryBound(to: UInt8.self))
                }
                var mismatch: Int?
                func check(_ line: Int) -> Bool {
                    if agrees(line) || mismatch == line { return true }
                    guard mismatch == nil else { return false }
                    mismatch = line
                    return true
                }
                for line in transitions where line < length { if !check(line) { return false } }
                for line in lines where !check(line) { return false }
                for index in 0..<count where !check(index * (length - 1) / max(1, count - 1)) { return false }
            }
            // Sampling can overrepresent antialiasing. The full pass enforces the tighter pixel budget.
            var remainingDifferences = max(1, sampleRows * sampleColumns / 4)
            var checkDamaged = !lines.isEmpty
            for index in 0..<sampleRows {
                let row = index * (rows - 1) / rowsBetweenSamples
                let oldRow = oldStart + row * context.bytesPerRow
                let newRow = newStart + row * next.context.bytesPerRow
                let oldBytes = oldRow.assumingMemoryBound(to: UInt8.self)
                let newBytes = newRow.assumingMemoryBound(to: UInt8.self)
                for column in 0..<sampleColumns {
                    let byte = 4 * (column * (columns - 1) / columnsBetweenSamples)
                    guard oldRow.load(fromByteOffset: byte, as: UInt32.self) != newRow.load(fromByteOffset: byte, as: UInt32.self) else { continue }
                    guard remainingDifferences > 0 else { return false }
                    if !Self.matchesRoundedPixel(oldBytes + byte, newBytes + byte) {
                        guard checkDamaged else { return false }
                        checkDamaged = false
                    }
                    remainingDifferences -= 1
                }
            }
            return true
        }

        enum Comparison { case match, damaged, different }

        func matches(_ next: Raster, offset: PanoramaOffset, allowingRounding: Bool = false,
                     centerOnly: Bool = false) throws -> Bool {
            try comparison(next, offset: offset, allowingRounding: allowingRounding,
                           centerOnly: centerOnly, detectDamage: false) == .match
        }

        func comparison(_ next: Raster, offset: PanoramaOffset, allowingRounding: Bool,
                        centerOnly: Bool = false, detectDamage: Bool) throws -> Comparison {
            let overlapWidth = width - abs(offset.x)
            let overlapHeight = height - abs(offset.y)
            let columns = centerOnly ? min(32, overlapWidth) : overlapWidth
            let rows = centerOnly ? min(32, overlapHeight) : overlapHeight
            let insetX = (overlapWidth - columns) / 2
            let insetY = (overlapHeight - rows) / 2
            let oldX = max(0, offset.x) + insetX
            let oldY = max(0, offset.y) + insetY
            let newX = max(0, -offset.x) + insetX
            let newY = max(0, -offset.y) + insetY
            // A patch must never reject rounding the full overlap would accept.
            var remainingDifferences = allowingRounding ? max(1, overlapWidth * overlapHeight / 50) : 0
            var damaged = false
            for block in Swift.stride(from: 0, to: rows, by: 64) {
                try Task.checkCancellation()
                for row in block..<min(block + 64, rows) {
                    let oldRow = data + (oldY + row) * context.bytesPerRow + oldX * 4
                    let newRow = next.data + (newY + row) * next.context.bytesPerRow + newX * 4
                    guard memcmp(oldRow, newRow, columns * 4) != 0 else { continue }
                    guard remainingDifferences > 0 else { return .different }
                    let oldBytes = oldRow.assumingMemoryBound(to: UInt8.self)
                    let newBytes = newRow.assumingMemoryBound(to: UInt8.self)
                    for byte in Swift.stride(from: 0, to: columns * 4, by: 4) {
                        guard oldRow.load(fromByteOffset: byte, as: UInt32.self) != newRow.load(fromByteOffset: byte, as: UInt32.self) else { continue }
                        guard remainingDifferences > 0 else { return .different }
                        if !Self.matchesRoundedPixel(oldBytes + byte, newBytes + byte) {
                            guard detectDamage, !damaged else { return .different }
                            damaged = true
                        }
                        remainingDifferences -= 1
                    }
                }
            }
            return damaged ? .damaged : .match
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

        func matchesDetails(_ next: Raster, offset: PanoramaOffset, at points: [Anchor], radius: Int) -> Bool {
            let bytes = 4 * (2 * radius + 1)
            for point in points {
                let x = point.x + offset.x, y = point.y + offset.y
                guard x >= radius, x + radius < width, y >= radius, y + radius < height else { continue }
                // The distinct pixel can sit next to a repeated corner.
                for row in -radius...radius {
                    let old = data + (y + row) * context.bytesPerRow + 4 * (x - radius)
                    let new = next.data + (point.y + row) * next.context.bytesPerRow + 4 * (point.x - radius)
                    if memcmp(old, new, bytes) == 0 { continue }
                    for byte in Swift.stride(from: 0, to: bytes, by: 4) {
                        guard Self.matchesRoundedPixel(old.assumingMemoryBound(to: UInt8.self) + byte,
                                                       new.assumingMemoryBound(to: UInt8.self) + byte) else { return false }
                    }
                }
            }
            return true
        }

        func anchors(radius: Int, excluding ignored: Set<UInt64> = []) throws -> [UInt32: [Anchor]] {
            let stepX = max(1, width / 12)
            let stepY = max(1, height / 12)
            var result: [UInt32: [Anchor]] = [:]
            var cells = 0
            var occupied: [(Int, Int, Anchor)] = []
            func sample(left: Int, top: Int, awayFrom first: Anchor? = nil) -> Anchor? {
                for y in top..<min(height - radius, top + stepY) {
                    for x in left..<min(width - radius, left + stepX) {
                        if let first, abs(x - first.x) <= 2 * radius, abs(y - first.y) <= 2 * radius { continue }
                        let key = pixel(x, y)
                        guard isCorner(x, y, key) else { continue }
                        let hash = signature(x: x, y: y, radius: radius)
                        if ignored.contains(hash) || hash == first?.signature { continue }
                        let point = Anchor(x: x, y: y, signature: hash)
                        result[key, default: []].append(point)
                        return point
                    }
                }
                return nil
            }
            // Corners constrain both axes. Blank margins and long table rules cannot locate a viewport.
            for top in Swift.stride(from: radius, to: height - radius, by: stepY) {
                try Task.checkCancellation()
                for left in Swift.stride(from: radius, to: width - radius, by: stepX) {
                    cells += 1
                    if let first = sample(left: left, top: top) { occupied.append((left, top, first)) }
                }
            }
            // On a sparse page all the shared details can land in the same cell.
            // Reuse empty cells' budget for a distinct, non-overlapping patch.
            if occupied.count * 2 <= cells {
                for (left, top, first) in occupied {
                    try Task.checkCancellation()
                    _ = sample(left: left, top: top, awayFrom: first)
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
