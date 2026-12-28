import CoreGraphics

struct AnnotationMeasurement {
    enum Mode: String, CaseIterable, Identifiable {
        case inspect = "Inspect"
        case horizontal = "Horizontal Length"
        case vertical = "Vertical Length"
        case area = "Area Dimensions"
        case automatic = "Detect Edges"
        case color = "Color Sample"

        var id: Self { self }
    }

    enum Shape: Equatable {
        case length(CGPoint, CGPoint)
        case area(CGRect)
        case color(CGPoint, MeasurementPixels.Sample)
    }

    let shape: Shape
    let label: String

    static func resolve(_ mark: AnnotationMark, source: CGImage) -> Self? {
        let size = CGSize(width: source.width, height: source.height)
        let start = roundedEdge(mark.position(mark.start, size: size))
        let end = roundedEdge(mark.position(mark.end, size: size))
        switch mark.style.measurement {
        case .inspect:
            return nil
        case .horizontal:
            let width = Int(abs(end.x - start.x))
            guard width > 0 else { return nil }
            return .init(shape: .length(start, CGPoint(x: end.x, y: start.y)), label: "\(width) px")
        case .vertical:
            let height = Int(abs(end.y - start.y))
            guard height > 0 else { return nil }
            return .init(shape: .length(start, CGPoint(x: start.x, y: end.y)), label: "\(height) px")
        case .area:
            let rect = rectangle(from: start, to: end)
            guard !rect.isEmpty else { return nil }
            return area(rect)
        case .automatic:
            let bounds = CGRect(origin: .zero, size: size)
            let selection = start == end ? bounds : bounds.intersection(rectangle(from: start, to: end))
            guard !selection.isEmpty else { return nil }
            if start != end, let frame = ElementMeasurement.image(source).enclosed(in: selection, tolerance: mark.style.edgeTolerance) {
                return area(frame)
            }
            let target = start == end ? mark.position(mark.end, size: size) : CGPoint(x: selection.midX, y: selection.midY)
            let pixel = pixelCoordinate(target, inside: selection)
            guard let snapped = spans(in: source, through: pixel, inside: selection, tolerance: mark.style.edgeTolerance)
            else { return nil }
            return area(snapped)
        case .color:
            let bounds = CGRect(origin: .zero, size: size)
            let pixel = pixelCoordinate(mark.position(mark.end, size: size), inside: bounds)
            let region = CGRect(origin: pixel, size: CGSize(width: 1, height: 1))
            guard let crop = source.cropping(to: region),
                  let sample = try? MeasurementPixels(crop).color(at: .zero) else { return nil }
            return .init(shape: .color(CGPoint(x: pixel.x + 0.5, y: pixel.y + 0.5), sample), label: sample.hex)
        }
    }

    private static func roundedEdge(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x.rounded(), y: point.y.rounded())
    }

    private static func rectangle(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(start.x - end.x), height: abs(start.y - end.y))
    }

    private static func pixelCoordinate(_ point: CGPoint, inside bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x.rounded(.down), bounds.minX), bounds.maxX - 1),
                y: min(max(point.y.rounded(.down), bounds.minY), bounds.maxY - 1))
    }

    private static func area(_ rect: CGRect) -> Self {
        let label = "\(Int(rect.width)) × \(Int(rect.height)) px · (\(Int(rect.minX)), \(Int(rect.minY)))"
        return .init(shape: .area(rect), label: label)
    }

    private static func spans(in source: CGImage, through pixel: CGPoint, inside selection: CGRect,
                              tolerance: Int) -> CGRect? {
        // The ruler samples two cross sections, so a long screenshot needs no second full-size bitmap.
        let row = CGRect(x: selection.minX, y: pixel.y, width: selection.width, height: 1)
        let column = CGRect(x: pixel.x, y: selection.minY, width: 1, height: selection.height)
        guard let rowImage = source.cropping(to: row), let columnImage = source.cropping(to: column),
              let rowPixels = try? MeasurementPixels(rowImage), let columnPixels = try? MeasurementPixels(columnImage),
              let horizontal = rowPixels.span(at: CGPoint(x: pixel.x - row.minX, y: 0), tolerance: tolerance),
              let vertical = columnPixels.span(at: CGPoint(x: 0, y: pixel.y - column.minY), tolerance: tolerance)
        else { return nil }
        return CGRect(x: row.minX + horizontal.minX, y: column.minY + vertical.minY,
                      width: horizontal.width, height: vertical.height)
    }
}
