import AppKit
import SwiftUI

enum PinImageText {
    case recognizing
    case ready(ImageTextRecognition.PositionedText, selection: ClosedRange<Int>?)
    case failed(String)
}

enum PinOCR {
    static func pixels(_ image: NSImage, region: CGRect?) throws -> CGImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw CocoaError(.fileReadCorruptFile) }
        guard let region else { return cg }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        // Inverting a rotated viewport can move an integer edge by a few rounding steps.
        // Snap only that noise before rounding outward to include partially selected pixels.
        func edge(_ fraction: CGFloat, _ extent: CGFloat, _ rule: FloatingPointRoundingRule) -> CGFloat {
            let pixel = fraction * extent
            let nearest = pixel.rounded()
            return abs(pixel - nearest) <= 8 * extent.ulp ? nearest : pixel.rounded(rule)
        }
        let left = edge(region.minX, width, .down), top = edge(region.minY, height, .down)
        let right = edge(region.maxX, width, .up), bottom = edge(region.maxY, height, .up)
        let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !rect.isNull, let cropped = cg.cropping(to: rect) else { throw CocoaError(.fileReadCorruptFile) }
        return cropped
    }

    static func copy(_ text: String, range: NSRange, to board: NSPasteboard) -> Bool {
        let value = text as NSString
        guard range.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= value.length, range.length <= value.length - range.location else { return false }
        board.clearContents()
        return board.setString(value.substring(with: range), forType: .string)
    }

    static func displayedBounds(_ fragment: ImageTextRecognition.PositionedText.Fragment, image: CGSize,
                                transform: CGAffineTransform, clippedTo view: CGRect) -> CGRect {
        let box = fragment.bounds
        let original = CGRect(x: box.minX * image.width, y: box.minY * image.height,
                              width: box.width * image.width, height: box.height * image.height)
        return original.applying(transform).intersection(view)
    }

    static func fragment(in text: ImageTextRecognition.PositionedText, at point: CGPoint, image: CGSize,
                         transform: CGAffineTransform, view: CGRect, extending: Bool) -> Int? {
        var closest: Int?
        var distance: CGFloat = extending ? .infinity : 9
        for (index, fragment) in text.fragments.enumerated() {
            let rect = displayedBounds(fragment, image: image, transform: transform, clippedTo: view)
            guard !rect.isEmpty else { continue }
            let x = max(rect.minX - point.x, point.x - rect.maxX, 0)
            let y = max(rect.minY - point.y, point.y - rect.maxY, 0)
            let distanceSquared = x * x + y * y
            if distanceSquared == 0 { return index }
            if distanceSquared < distance {
                closest = index
                distance = distanceSquared
            }
        }
        return closest
    }
}

private struct SelectablePinText: NSViewRepresentable {
    let text: String
    @Binding var selection: NSRange
    @ObservedObject private var preferences = NavewayPreferences.shared

    final class Coordinator: NSObject, NSTextViewDelegate {
        var selection: Binding<NSRange>
        init(selection: Binding<NSRange>) { self.selection = selection }
        func textViewDidChangeSelection(_ notification: Notification) {
            if let view = notification.object as? NSTextView { selection.wrappedValue = view.selectedRange() }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let field = scroll.documentView as? NSTextView {
            field.isEditable = false; field.isSelectable = true; field.isRichText = false
            field.font = .systemFont(ofSize: 14); field.delegate = context.coordinator; field.string = text
            field.textContainerInset = NSSize(width: 6, height: 6)
        }
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let field = view.documentView as? NSTextView else { return }
        field.setAccessibilityLabel(preferences.text("Recognized pin text"))
        if field.string != text { field.string = text }
    }
}

struct PinOCRResult: View {
    @ObservedObject var pin: FloatingPin
    @ViewState private var selection = NSRange(location: 0, length: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recognized Text").font(.title2.bold())
            Text(pin.title).foregroundStyle(.secondary)
            if pin.recognizing { ProgressView("Reading this pin…") }
            else if let error = pin.recognitionError { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            else { SelectablePinText(text: pin.recognizedText, selection: $selection) }
            HStack {
                Button("Copy Selection") { _ = PinOCR.copy(pin.recognizedText, range: selection, to: .general) }
                    .disabled(selection.length == 0 || pin.recognizedText.isEmpty)
                Button("Copy All") { _ = PinOCR.copy(pin.recognizedText, range: NSRange(location: 0, length: (pin.recognizedText as NSString).length), to: .general) }
                    .disabled(pin.recognizedText.isEmpty)
                Spacer()
                Button("Done") { pin.showsOCR = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(14).frame(minWidth: 340, minHeight: 190)
    }
}
