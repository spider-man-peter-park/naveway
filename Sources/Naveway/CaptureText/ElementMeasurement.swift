import CoreGraphics
import simd

enum ElementMeasurement {
    case display(MeasurementPixels)
    case image(CGImage)

    // Keep live drag updates cheap. Resolve larger boxes when the pointer is released.
    static func canPreview(_ box: CGRect) -> Bool {
        box.width * box.height <= 256 * 256
    }

    private typealias Pixel = SIMD4<UInt8>

    // Read long annotations in strips. A screen measurement can use the already converted display.
    private func read(_ rect: CGRect, _ body: (MeasurementPixels, Int, Int) -> Void) -> Bool {
        switch self {
        case .display(let pixels):
            guard CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height).contains(rect) else { return false }
            body(pixels, Int(rect.minX), Int(rect.minY))
        case .image(let image):
            guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(rect),
                  let crop = image.cropping(to: rect), let pixels = try? MeasurementPixels(crop) else { return false }
            body(pixels, 0, 0)
        }
        return true
    }

    private static func matches(_ a: Pixel, _ b: Pixel, limit: UInt8) -> Bool {
        (pointwiseMax(a, b) &- pointwiseMin(a, b)).max() <= limit
    }

    private func background(in rect: CGRect, limit: UInt8) -> Pixel? {
        var edges: [Pixel] = []
        let w = Int(rect.width), h = Int(rect.height)
        for y in [rect.minY, rect.maxY - 1] {
            let line = CGRect(x: rect.minX, y: y, width: rect.width, height: 1)
            guard read(line, { pixels, x0, y0 in
                for i in 0..<32 { edges.append(pixels.rgba(x: x0 + (w - 1) * i / 31, y: y0)) }
            }) else { return nil }
        }
        for x in [rect.minX, rect.maxX - 1] {
            let line = CGRect(x: x, y: rect.minY, width: 1, height: rect.height)
            guard read(line, { pixels, x0, y0 in
                for i in 0..<32 { edges.append(pixels.rgba(x: x0, y: y0 + (h - 1) * i / 31)) }
            }) else { return nil }
        }
        var median = Pixel.zero
        for channel in 0..<4 { median[channel] = edges.map { $0[channel] }.sorted()[edges.count / 2] }
        let similar = edges.filter { Self.matches($0, median, limit: limit) }.count
        return similar * 4 >= edges.count * 3 ? median : nil
    }

    private struct Extent {
        var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0, count = 0

        mutating func include(x: Int, y: Int) {
            x0 = min(x0, x)
            y0 = min(y0, y)
            x1 = max(x1, x + 1)
            y1 = max(y1, y + 1)
            count += 1
        }

        mutating func merge(_ other: Self) {
            x0 = min(x0, other.x0)
            y0 = min(y0, other.y0)
            x1 = max(x1, other.x1)
            y1 = max(y1, other.y1)
            count += other.count
        }
    }

    // A box around a control may have text or a hollow center. Group the contrasting pixels,
    // keeping exact outer coordinates even when several pixels share one connectivity cell.
    func enclosed(in selection: CGRect, tolerance: Int) -> CGRect? {
        let rect = selection.integral
        guard rect.width >= 4, rect.height >= 4, rect.width <= 1_000_000, rect.height <= 1_000_000 else { return nil }
        let limit = UInt8(clamping: tolerance)
        guard let background = background(in: rect, limit: limit) else { return nil }
        let width = Int(rect.width), height = Int(rect.height)
        let stepX = (width + 255) / 256, stepY = (height + 255) / 256
        let columns = (width + stepX - 1) / stepX, rows = (height + stepY - 1) / stepY
        var cells = [Extent](repeating: Extent(), count: columns * rows)
        let stripHeight = max(1, 1_048_576 / width)
        for start in stride(from: 0, to: height, by: stripHeight) {
            let count = min(height - start, stripHeight)
            let strip = CGRect(x: rect.minX, y: rect.minY + CGFloat(start), width: rect.width, height: CGFloat(count))
            guard read(strip, { pixels, x0, y0 in
                for y in 0..<count {
                    let row = ((start + y) / stepY) * columns
                    for x in 0..<width where !Self.matches(pixels.rgba(x: x0 + x, y: y0 + y), background, limit: limit) {
                        cells[row + x / stepX].include(x: x, y: start + y)
                    }
                }
            }) else { return nil }
        }
        var best: Extent?
        var stack: [Int] = []
        for first in cells.indices where cells[first].count > 0 {
            var frame = cells[first]
            cells[first].count = 0
            stack.append(first)
            while let index = stack.popLast() {
                let x = index % columns, y = index / columns
                for row in max(0, y - 1)...min(y + 1, rows - 1) {
                    for col in max(0, x - 1)...min(x + 1, columns - 1) {
                        let neighbor = row * columns + col
                        guard cells[neighbor].count > 0 else { continue }
                        frame.merge(cells[neighbor])
                        cells[neighbor].count = 0
                        stack.append(neighbor)
                    }
                }
            }
            guard frame.x0 > 0, frame.y0 > 0, frame.x1 < width, frame.y1 < height,
                  frame.x1 - frame.x0 >= 2, frame.y1 - frame.y0 >= 2, frame.count >= 4 else { continue }
            if let prior = best {
                let area = (frame.x1 - frame.x0) * (frame.y1 - frame.y0)
                let previous = (prior.x1 - prior.x0) * (prior.y1 - prior.y0)
                if area < previous || (area == previous && frame.count <= prior.count) { continue }
            }
            best = frame
        }
        guard let best else { return nil }
        return CGRect(x: rect.minX + CGFloat(best.x0), y: rect.minY + CGFloat(best.y0),
                      width: CGFloat(best.x1 - best.x0), height: CGFloat(best.y1 - best.y0))
    }
}
