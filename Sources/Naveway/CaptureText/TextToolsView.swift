import SwiftUI
import UniformTypeIdentifiers

struct TextToolsView: View {
    @Binding var inbox: SelectionInbox
    let selectionMessage: String?
    @ViewState private var translator = false
    @ViewState private var continuous = false
    @ViewState private var presentationID = 0
    @ViewState private var recognitionTask: Task<Void, Never>?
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
                TranslationAction(text: text, presentationID: presentationID)
                if #available(macOS 15.0, *) {
                    Button("Translation Workspace…") { translator = true }
                }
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
        .sheet(isPresented: $translator) {
            if #available(macOS 15.0, *) {
                TranslationWorkspace(text: text)
            }
        }
        .onChange(of: inbox.revision, initial: true) {
            recognitionTask?.cancel()
            recognitionTask = nil
            recognizing = false
            guard let selected = inbox.consume() else { return }
            text = selected
            message = ""
            presentationID += 1
        }
        .onDisappear { recognitionTask?.cancel() }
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
        let selectedAtStart = inbox.revision
        recognitionTask = Task {
            defer {
                if !Task.isCancelled, inbox.revision == selectedAtStart { recognizing = false }
            }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: url, options: .mappedIfSafe)
                }.value
                let result = try await ImageTextRecognition.recognize(data)
                guard !Task.isCancelled, inbox.revision == selectedAtStart else { return }
                text = continuous && !text.isEmpty ? text + "\n" + result : result
            } catch {
                if !Task.isCancelled, inbox.revision == selectedAtStart { message = error.localizedDescription }
            }
        }
    }
}
