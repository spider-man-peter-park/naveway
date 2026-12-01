import CoreGraphics
import Foundation

struct DiskMapTile: Identifiable {
    // A nil node represents all remaining positive-sized children.
    let id: Int
    let node: Int?
    let name: String
    let bytes: Int64
    let frame: CGRect
}

enum DiskMapLayout {
    static let tileLimit = 24

    private struct Weight {
        let node: Int?
        let name: String
        let bytes: Int64
    }

    static func tiles<Children: Collection>(children: Children, totalBytes: Int64, in bounds: CGRect,
        limit: Int = tileLimit) -> [DiskMapTile] where Children.Element == DiskMapNode {
        guard bounds.width > 0, bounds.height > 0, totalBytes > 0, limit >= 2 else { return [] }
        let visible = children.count > limit ? limit - 1 : children.count
        var weights = children.prefix(visible).filter { $0.allocated > 0 }
            .map { Weight(node: $0.id, name: $0.name, bytes: $0.allocated) }
        let restBytes = totalBytes - weights.reduce(0) { $0 + $1.bytes }
        if restBytes > 0, visible < children.count {
            weights.append(Weight(node: nil, name: "\(children.count - visible) other items", bytes: restBytes))
        }
        var result: [DiskMapTile] = []
        func split(_ slice: ArraySlice<Weight>, in frame: CGRect) {
            guard let first = slice.first else { return }
            if slice.count == 1 {
                result.append(DiskMapTile(id: first.node ?? -1, node: first.node, name: first.name, bytes: first.bytes, frame: frame))
                return
            }
            let total = slice.reduce(0.0) { $0 + Double($1.bytes) }
            var pivot = slice.startIndex + 1
            var part = Double(first.bytes)
            while pivot < slice.endIndex - 1 {
                let next = part + Double(slice[pivot].bytes)
                if abs(next - total / 2) > abs(part - total / 2) { break }
                part = next
                pivot += 1
            }
            let horizontal = frame.width >= frame.height
            let span = (horizontal ? frame.width : frame.height) * CGFloat(part / total)
            let halves = frame.divided(atDistance: span, from: horizontal ? .minXEdge : .minYEdge)
            split(slice[..<pivot], in: halves.slice)
            split(slice[pivot...], in: halves.remainder)
        }
        split(weights[...], in: bounds)
        return result
    }
}
