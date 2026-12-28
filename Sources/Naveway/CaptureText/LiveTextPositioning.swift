import AppKit
import VisionKit

enum LiveTextPositioning {
    @MainActor
    static func locate(_ analysis: ImageAnalysis, in image: CGImage,
                       positions: ImageTextRecognition.TextPositions) throws -> ImageTextRecognition.PositionedText {
        // AppKit supplies range frames in screen coordinates, even for a window that is never presented.
        let scale = min(1, 800 / Double(max(image.width, image.height)))
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        let photo = NSImageView(frame: frame)
        photo.image = NSImage(cgImage: image, size: size)
        photo.imageScaling = .scaleAxesIndependently
        window.contentView = photo
        let overlay = ImageAnalysisOverlayView(frame: frame)
        overlay.trackingImageView = photo
        overlay.preferredInteractionTypes = [.textSelection]
        photo.addSubview(overlay)
        overlay.analysis = analysis
        overlay.layoutSubtreeIfNeeded()

        let areas = overlay.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }
            .filter { $0.accessibilityRole() == .textArea } ?? []
        var text = ""
        var offset = 0
        var fragments: [ImageTextRecognition.PositionedText.Fragment] = []
        for area in areas {
            try Task.checkCancellation()
            guard let value = area.accessibilityValue() as? String,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // The accessibility text preserves physical lines that the transcript can join.
            if !text.isEmpty {
                text.append("\n")
                offset += 1
            }
            let spans = try ranges(in: value, positions: positions)
            let originalCount = fragments.count
            for span in spans {
                try Task.checkCancellation()
                let screenFrame = area.accessibilityFrame(for: span)
                guard let bounds = normalizedBounds(screenFrame, window: window, overlay: overlay) else {
                    if positions == .lines { throw VisionRequestExecution.Failure.timedOut }
                    continue
                }
                let range = NSRange(location: offset + span.location, length: span.length)
                if fragments.count > originalCount, let last = fragments.last,
                   last.bounds == bounds, NSMaxRange(last.range) == range.location {
                    fragments[fragments.count - 1] = .init(
                        range: NSRange(location: last.range.location, length: last.range.length + range.length), bounds: bounds)
                } else {
                    fragments.append(.init(range: range, bounds: bounds))
                }
            }
            guard fragments.count > originalCount else { throw VisionRequestExecution.Failure.timedOut }
            text.append(value)
            offset += value.utf16.count
        }
        guard !fragments.isEmpty, text.filter({ !$0.isWhitespace }) == overlay.text.filter({ !$0.isWhitespace }) else {
            throw VisionRequestExecution.Failure.timedOut
        }
        return .init(text: text, fragments: fragments)
    }

    private static func ranges(in text: String, positions: ImageTextRecognition.TextPositions) throws -> [NSRange] {
        var spans: [NSRange] = []
        switch positions {
        case .lines:
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { substring, range, _, _ in
                if substring?.allSatisfy(\.isWhitespace) == false { spans.append(NSRange(range, in: text)) }
            }
        case .characters:
            for (offset, index) in text.indices.enumerated() {
                if offset.isMultiple(of: 32) { try Task.checkCancellation() }
                guard !text[index].isWhitespace else { continue }
                spans.append(NSRange(index..<text.index(after: index), in: text))
            }
        }
        return spans
    }

    @MainActor
    private static func normalizedBounds(_ screenFrame: CGRect, window: NSWindow,
                                         overlay: ImageAnalysisOverlayView) -> CGRect? {
        guard !screenFrame.isEmpty, [screenFrame.minX, screenFrame.minY, screenFrame.width, screenFrame.height].allSatisfy(\.isFinite)
        else { return nil }
        let local = overlay.convert(window.convertFromScreen(screenFrame), from: nil).intersection(overlay.bounds)
        guard !local.isEmpty else { return nil }
        let size = overlay.bounds.size
        let top = overlay.isFlipped ? local.minY : size.height - local.maxY
        return CGRect(x: local.minX / size.width, y: top / size.height,
                      width: local.width / size.width, height: local.height / size.height)
    }
}
