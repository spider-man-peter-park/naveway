import AppKit

/// Two opaque, overlapping panels with a known visible portion on the main display.
struct WindowBoundsCheckLayout: Equatable {
    let back: CGRect
    let front: CGRect
    let visible: CGRect

    var isClipped: Bool { visible != back }
    var overlap: CGRect { front.intersection(visible) }

    var hitPoint: CGPoint {
        let x = front.midX > back.midX ? visible.minX + 12 : visible.maxX - 12
        return CGPoint(x: x, y: visible.midY)
    }

    func frame(for panel: CaptureCheckPanel) -> CGRect? {
        switch panel {
        case .back: back
        case .front: front
        case .cover: nil
        }
    }

    func panel(at point: CGPoint) -> CaptureCheckPanel {
        front.contains(CGPoint(x: visible.minX + point.x, y: visible.minY + point.y)) ? .front : .back
    }

    static func onDisplay(_ bounds: CGRect) -> Self? {
        let back = CaptureCheckPanel.back.frame(on: bounds)
        let front = CaptureCheckPanel.front.frame(on: bounds)
        guard bounds.contains(back), bounds.contains(front) else { return nil }
        return Self(back: back, front: front, visible: back)
    }

    static func spanning(_ main: CGRect, adjacent: CGRect) -> Self? {
        guard main.width >= 320, main.height >= 320, adjacent.width >= 160, adjacent.height >= 160,
              !main.intersects(adjacent) || main.intersection(adjacent).isEmpty else { return nil }
        let size = CaptureCheckPanel.back.rect.size
        let back: CGRect
        let front: CGRect
        if adjacent.maxX == main.minX || adjacent.minX == main.maxX {
            let start = max(main.minY, adjacent.minY), end = min(main.maxY, adjacent.maxY)
            guard end - start >= 240 else { return nil }
            let left = adjacent.maxX == main.minX
            let x = left ? main.minX - 40 : main.maxX - 120
            back = CGRect(origin: CGPoint(x: x, y: floor((start + end) / 2) - 50), size: size)
            front = back.offsetBy(dx: left ? 80 : -80, dy: 50)
        } else if adjacent.maxY == main.minY || adjacent.minY == main.maxY {
            let start = max(main.minX, adjacent.minX), end = min(main.maxX, adjacent.maxX)
            guard end - start >= 400 else { return nil }
            let above = adjacent.maxY == main.minY
            let y = above ? main.minY - 24 : main.maxY - 76
            back = CGRect(origin: CGPoint(x: floor((start + end) / 2) - 80, y: y), size: size)
            front = back.offsetBy(dx: 80, dy: above ? 50 : -50)
        } else {
            return nil
        }
        let visible = back.intersection(main)
        guard main.contains(front), !back.intersection(adjacent).isEmpty, !front.intersection(visible).isEmpty else { return nil }
        return Self(back: back, front: front, visible: visible)
    }

    @MainActor static func acrossDisplays() -> Self? {
        let main = CGMainDisplayID()
        for id in CaptureDisplay.connected().map(\.id).sorted() where id != main {
            if let layout = spanning(CGDisplayBounds(main), adjacent: CGDisplayBounds(id)) { return layout }
        }
        return nil
    }
}
