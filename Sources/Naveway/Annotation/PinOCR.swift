import AppKit
import SwiftUI

enum PinOCR {
    static func pixels(_ image: NSImage, region: CGRect?) throws -> CGImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw CocoaError(.fileReadCorruptFile) }
        guard let region else { return cg }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        let rect = CGRect(x: region.minX * width, y: region.minY * height, width: region.width * width, height: region.height * height)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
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
}

private struct SelectablePinText: NSViewRepresentable {
    let text: String
    @Binding var selection: NSRange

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
            field.setAccessibilityLabel("Recognized pin text")
        }
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        if let field = view.documentView as? NSTextView, field.string != text { field.string = text }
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
            else if let error = pin.recognitionError { Text(error).foregroundStyle(.secondary) }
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
