import SwiftUI
import UniformTypeIdentifiers

struct TextToolsView: View {
    @Binding var inbox: SelectionInbox
    let selectionMessage: String?
    @ViewState private var translator = false
    @ViewState private var comparison = false
    @ViewState private var imageTranslator = false
    @ViewState private var dictionary = false
    @ViewState private var continuous = false
    @ViewState private var recognitionMode: ImageTextRecognition.Mode = .textAndQR
    @ViewState private var autoCopy = false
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
                Button("Recognize Images…", systemImage: "text.viewfinder", action: selectImages)
                Button("Recognize Screen…", systemImage: "viewfinder", action: selectRegion)
                if recognizing { ProgressView().controlSize(.small).accessibilityLabel("Recognizing text") }
            }
            .disabled(recognizing)
            HStack {
                Picker("Offline OCR", selection: $recognitionMode) {
                    ForEach(ImageTextRecognition.Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Toggle("Append OCR", isOn: $continuous)
                Toggle("Copy OCR Result", isOn: $autoCopy)
            }
            .toggleStyle(.checkbox)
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
            HStack {
                Button("Look Up…", systemImage: "text.book.closed") { dictionary = true }
                if #available(macOS 15.0, *) {
                    Button("Translate Original Image…", systemImage: "photo") { imageTranslator = true }
                    Button("Compare Services…", systemImage: "rectangle.split.2x1") { comparison = true }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .sheet(isPresented: $translator) {
            if #available(macOS 15.0, *) {
                TranslationWorkspace(text: text)
            }
        }
        .sheet(isPresented: $comparison) {
            if #available(macOS 15.0, *) {
                ComparisonWorkspace(text: text)
            }
        }
        .sheet(isPresented: $dictionary) { DictionaryWorkspace(initialTerm: text) }
        .sheet(isPresented: $imageTranslator) {
            if #available(macOS 15.0, *) {
                ImageTranslationWorkspace()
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

    private func selectImages() {
        let picker = NSOpenPanel()
        picker.title = "Select Images to Recognize"
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        let urls = picker.urls
        let mode = recognitionMode
        recognize { try await ImageTextRecognition.recognizeFiles(urls, mode: mode) }
    }

    private func selectRegion() {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            message = "Allow screen recording for Naveway in System Settings, then reopen the app."
            return
        }
        let mode = recognitionMode
        recognize {
            guard let capture = try await captureRegion() else { return nil }
            let text = try await ImageTextRecognition.recognize(capture, mode: mode)
            return ImageTextRecognition.Batch(texts: [text])
        }
    }

    private func captureRegion() async throws -> Data? {
        NSApp.hide(nil)
        defer {
            NSApp.unhide(nil)
            NSApp.activate()
        }
        try await Task.sleep(for: .milliseconds(200))
        return try await ScreenCapture.capture(.region)
    }

    private func recognize(load: @escaping @MainActor () async throws -> ImageTextRecognition.Batch?) {
        recognizing = true
        message = ""
        let selectedAtStart = inbox.revision
        let append = continuous
        let copy = autoCopy
        recognitionTask = Task {
            defer {
                if !Task.isCancelled, inbox.acceptsOCR(startedAt: selectedAtStart) { recognizing = false }
            }
            do {
                guard let batch = try await load(), !Task.isCancelled,
                      inbox.acceptsOCR(startedAt: selectedAtStart) else { return }
                message = batch.failureSummary ?? ""
                guard !batch.texts.isEmpty else { return }
                text = append && !text.isEmpty ? text + "\n" + batch.text : batch.text
                if copy {
                    copyToClipboard(text)
                    message = ["OCR result copied.", batch.failureSummary].compactMap { $0 }.joined(separator: " ")
                }
            } catch {
                if !Task.isCancelled, inbox.acceptsOCR(startedAt: selectedAtStart) { message = error.localizedDescription }
            }
        }
    }
}
