import SwiftUI

struct WrappingControls: Layout {
    struct Arrangement {
        var frames = [CGRect]()
        var size = CGSize.zero

        init(sizes: [CGSize], width: CGFloat) {
            var next = CGPoint.zero
            for size in sizes {
                let item = CGSize(width: min(size.width, width), height: size.height)
                if next.x > 0, next.x + item.width > width { next = CGPoint(x: 0, y: self.size.height + 8) }
                let frame = CGRect(origin: next, size: item)
                frames.append(frame)
                self.size.width = max(self.size.width, frame.maxX)
                self.size.height = max(self.size.height, frame.maxY)
                next.x = frame.maxX + 6
            }
        }
    }

    private func arrangement(_ subviews: Subviews, width: CGFloat) -> Arrangement {
        let sizes = subviews.map { item in
            let ideal = item.sizeThatFits(.unspecified)
            return ideal.width <= width ? ideal : item.sizeThatFits(.init(width: width, height: nil))
        }
        return Arrangement(sizes: sizes, width: width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(subviews, width: bounds.width)
        for (item, frame) in zip(subviews, layout.frames) {
            item.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }
}
