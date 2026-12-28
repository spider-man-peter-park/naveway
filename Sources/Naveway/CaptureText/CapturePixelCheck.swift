import AppKit

/// Compare the magnifier and the ruler with a verified image of the two test panels.
@MainActor
struct CapturePixelCheck {
    private(set) var previews = 0
    private(set) var copies = 0
    private(set) var ruler: CaptureCheckImage?
    private(set) var pointSizeMatches = false

    var details: [String: Any] {
        var result: [String: Any] = ["previews": previews, "copies": copies, "pointSizeMatches": pointSizeMatches]
        if let ruler {
            result["width"] = ruler.width
            result["height"] = ruler.height
            result["wrongPixels"] = ruler.mismatches
            result["dpiMatches"] = ruler.dpiMatches
        }
        return result
    }

    mutating func verify(_ image: CGImage, origin: CGPoint, scale: CGFloat, display: CaptureDisplay,
                         layout: WindowBoundsCheckLayout,
                         capture: @escaping @MainActor (CGRect) async throws -> CGImage) async throws -> Bool {
        let reference = try MeasurementPixels(image)
        let visible = layout.visible, overlap = layout.overlap
        let measured = CGRect(x: (overlap.minX - visible.minX) * scale, y: (overlap.minY - visible.minY) * scale,
                              width: overlap.width * scale, height: overlap.height * scale)
        let center = CGPoint(x: measured.midX, y: measured.midY)
        guard let span = reference.span(at: center, tolerance: 12), span == measured else { return false }

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try CaptureExport.measuredPNG(image, selection: span, scale: scale)
        guard CaptureExport.copyPNG(png, to: board), let pasted = board.data(forType: .png),
              let bitmap = NSBitmapImageRep(data: pasted) else { return false }
        let crop = WindowBoundsCheckLayout(back: layout.back, front: layout.front, visible: overlap)
        ruler = CaptureCheckImage(png: pasted, scale: scale, region: crop)
        pointSizeMatches = abs(bitmap.size.width - overlap.width) < 0.1 && abs(bitmap.size.height - overlap.height) < 0.1
        guard ruler?.passed == true, pointSizeMatches,
              let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
                                         isARepeat: false, keyCode: 8) else { return false }

        // Touch all four corners, then both sides of each one-pixel color transition.
        let x = measured.minX == 0 ? measured.maxX : measured.minX
        let y = measured.minY == 0 ? measured.maxY : measured.minY
        let lastX = CGFloat(image.width - 1), lastY = CGFloat(image.height - 1)
        let samples = [CGPoint.zero, CGPoint(x: lastX, y: 0), CGPoint(x: 0, y: lastY), CGPoint(x: lastX, y: lastY),
                       CGPoint(x: x - 1, y: center.y), CGPoint(x: x, y: center.y),
                       CGPoint(x: center.x, y: y - 1), CGPoint(x: center.x, y: y)]
        for (index, pixel) in samples.enumerated() {
            let magnify = index.isMultiple(of: 2)
            let point = CGPoint(x: (origin.x + pixel.x + 0.5) / scale, y: (origin.y + pixel.y + 0.5) / scale)
            guard let expected = reference.hex(at: pixel, includingPrefix: magnify) else { return false }
            let settings = CapturePixelInspector.Settings(showsMagnifier: magnify, includesHexPrefix: magnify)
            let inspector = CapturePixelInspector(display: display, settings: settings, clipboard: board, capture: capture)
            defer { inspector.stop() }
            let initial = board.changeCount
            if magnify {
                inspector.move(to: point)
                try await waitForUpdate { inspector.previewHex != nil }
                guard inspector.previewHex == expected, board.changeCount == initial else { return false }
                previews += 1
            }
            guard inspector.handleCopy(key, at: point) else { return false }
            try await waitForUpdate { board.changeCount != initial }
            guard board.changeCount != initial, board.string(forType: .string) == expected else { return false }
            copies += 1
        }
        return true
    }

    private func waitForUpdate(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }
}
