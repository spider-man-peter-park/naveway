import SwiftUI
import UniformTypeIdentifiers

struct TextToolsView: View {
    @ViewState private var text = ""
    @ViewState private var message = ""
    @ViewState private var recognizing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OCR & Translate").font(.largeTitle.bold())
            HStack {
                Button("Paste Text", systemImage: "clipboard") {
                    guard let contents = NSPasteboard.general.string(forType: .string),
                          !contents.isEmpty else {
                        message = "The clipboard does not contain text."
                        return
                    }
                    text = contents
                    message = ""
                }
                Button("Recognize Image", systemImage: "text.viewfinder", action: selectImage)
                if recognizing { ProgressView().controlSize(.small).accessibilityLabel("Recognizing text") }
            }
            .disabled(recognizing)
            TextEditor(text: $text)
                .font(.body)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                .accessibilityLabel("Text to translate")
                .disabled(recognizing)
                .frame(minHeight: 140)
            HStack {
                TranslationAction(text: text)
                    .buttonStyle(.borderedProminent)
                Button("Copy Text", systemImage: "doc.on.doc") {
                    copyToClipboard(text)
                    message = "Text copied."
                }
                .disabled(text.isEmpty)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func selectImage() {
        let picker = NSOpenPanel()
        picker.title = "Select an image to recognize"
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        recognizing = true
        message = ""
        Task {
            defer { recognizing = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: url, options: .mappedIfSafe)
                }.value
                text = try await ImageTextRecognition.recognize(data)
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
