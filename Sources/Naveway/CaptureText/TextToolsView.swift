import SwiftUI
import UniformTypeIdentifiers

struct TextToolsView: View {
    let request: SelectionRequest?
    let selectionMessage: String?
    @State private var continuous = false
    @State private var translateSelection = false
    @State private var text = ""
    @State private var message = ""
    @State private var recognizing = false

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
                Toggle("Append OCR", isOn: $continuous).toggleStyle(.checkbox)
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
                TranslationAction(text: text, presentAutomatically: translateSelection)
                    .id(request?.id)
                SpeechActions(text: text)
                    .buttonStyle(.borderedProminent)
                Button("Copy Text", systemImage: "doc.on.doc") {
                    copyToClipboard(text)
                    message = "Text copied."
                }
                .disabled(text.isEmpty)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .onChange(of: request?.id, initial: true) {
            if let request {
                text = request.text
                message = ""
                translateSelection = true
            } else { translateSelection = false }
        }
        .onChange(of: selectionMessage, initial: true) {
            if let selectionMessage { message = selectionMessage }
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
                let result = try await ImageTextRecognition.recognize(data)
                text = continuous && !text.isEmpty ? text + "\n" + result : result
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
