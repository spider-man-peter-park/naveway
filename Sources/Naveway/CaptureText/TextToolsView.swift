import SwiftUI
import UniformTypeIdentifiers

struct TextPageOCRFiles {
    let files: ImageTextRecognition.FileBatch
    let processing: OCRProcessing
    let prefix: String
    private(set) var displayed: String
    private(set) var retryFailedOnly = false

    init(_ urls: [URL], processing: OCRProcessing, text: String, append: Bool) {
        files = .init(urls)
        self.processing = processing
        prefix = append ? text : ""
        displayed = text
    }

    func matches(_ text: String, processing: OCRProcessing) -> Bool {
        displayed == text && self.processing == processing
    }

    mutating func update(after batch: ImageTextRecognition.Batch, text: String) {
        displayed = text
        retryFailedOnly = !batch.outputs.isEmpty && !batch.failures.isEmpty
    }
}

extension ImageTextRecognition.Batch {
    @MainActor func applyToTextPage(_ text: inout String, appendingTo prefix: String,
                                    clipboardRevision: Int?, board: NSPasteboard = .general) -> [LocalizedStringKey] {
        var messages: [LocalizedStringKey] = []
        if let warning = failureSummary?.label ?? notice.map({ LocalizedStringKey($0) }) {
            messages.append(warning)
        }
        if !outputs.isEmpty, !hasNewOutputs { return messages }
        let block = self.text
        guard !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return messages.isEmpty ? ["No text was recognized."] : messages
        }
        text = prefix.isEmpty ? block : prefix + "\n" + block
        if let clipboardRevision {
            let issue = QuickOCRResult.copy(text, expectedRevision: clipboardRevision, to: board)
            messages.append(issue ?? "OCR result copied.")
        }
        return messages
    }
}

struct OCRNotices: View {
    let messages: [LocalizedStringKey]

    var body: some View {
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(messages.indices, id: \.self) { Text(messages[$0]) }
            }.foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

struct TextToolsView: View {
    private enum ScrollTarget { case heading }

    @Binding var inbox: SelectionInbox
    var chooseImages: @MainActor () -> [URL] = TextToolsView.pickImages
    var clipboard: NSPasteboard = .general
    @ViewState private var fileRetry: TextPageOCRFiles?
    @ViewState private var translator = false
    @ViewState private var comparison = false
    @ViewState private var imageTranslator = false
    @ViewState private var dictionary: DictionaryLookup.Request?
    @ViewState private var highlighted: String?
    @ViewState private var continuous = false
    @AppStorage("bob.workflow.ocr") private var ocrProvider = ""
    private var ocrSettings = OCRProcessingPreferences()
    private var processing: OCRProcessing { ocrSettings.processing(for: ocrProvider) }
    @ViewState private var autoCopy = false
    @ViewState private var presentationID = 0
    @ViewState private var recognitionTask: Task<Void, Never>?
    @ViewState private var text = ""
    @ViewState private var messages: [LocalizedStringKey] = []
    @ViewState private var neededPermission: NavewayPermission?
    @ViewState private var recognizing = false

    var body: some View {
        ScrollViewReader { scroll in
            GeometryReader { viewport in
                ScrollView {
                    workspace
                        .frame(minHeight: viewport.size.height, alignment: .topLeading)
                }
            }
            .onChange(of: inbox.revision, initial: true) {
                cancelRecognition()
                guard let request = inbox.consumeRequest() else { return }
                neededPermission = nil
                if let feedback = request.feedback {
                    messages = []
                    switch feedback {
                    case .message(let detail): messages = [BobServiceMessage(detail).label]
                    case .permission(let permission): neededPermission = permission
                    }
                    scroll.scrollTo(ScrollTarget.heading, anchor: .top)
                    return
                }
                if let selected = request.text { text = selected }
                else if request.destination == .workspace { text = "" }
                else { return }
                messages = []
                if request.destination == .workspace, #available(macOS 15.0, *) {
                    translator = true
                } else if request.text != nil {
                    presentationID += 1
                }
            }
        }
        .navewaySheet(isPresented: $translator) {
            if #available(macOS 15.0, *) {
                TranslationWorkspace(text: $text)
            }
        }
        .navewaySheet(isPresented: $comparison) {
            if #available(macOS 15.0, *) {
                ComparisonWorkspace(text: text)
            }
        }
        .navewaySheet(item: $dictionary) { DictionaryWorkspace(initialTerm: $0.term) }
        .navewaySheet(isPresented: $imageTranslator) {
            if #available(macOS 15.0, *) {
                ImageTranslationWorkspace()
            }
        }
        .onChange(of: text) {
            if fileRetry?.displayed != text { fileRetry = nil }
        }
        .onChange(of: processing) { fileRetry = nil }
        .onDisappear { cancelRecognition() }
    }

    @ViewBuilder private var sourceEditor: some View {
        if #available(macOS 15.0, *) {
            DictionarySelectableInput(text: text, highlighted: $highlighted) { selection in
                TextEditor(text: $text, selection: selection)
            }
        } else {
            TextEditor(text: $text)
        }
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OCR & Translate").font(.largeTitle.bold()).id(ScrollTarget.heading)
            if let neededPermission {
                NavewayPermissionNotice(permission: neededPermission)
            }
            OCRNotices(messages: messages)
            WrappingControls {
                Button("Paste Text", systemImage: "clipboard") {
                    guard let contents = clipboard.string(forType: .string),
                          !contents.isEmpty else {
                        messages = ["The clipboard does not contain text."]
                        return
                    }
                    text = contents
                    messages = []
                }
                Button("Recognize Images…", systemImage: "text.viewfinder", action: selectImages)
                Button("Recognize Screen…", systemImage: "viewfinder", action: selectRegion)
                Button("Recognize Clipboard Image", systemImage: "photo.on.rectangle", action: recognizeClipboard)
            }
            .disabled(recognizing)
            NavewayPermissionNotice(permission: .screenRecording)
            WrappingControls {
                BobWorkflowPicker(kind: .ocr, title: "OCR service", nativeName: "Apple Vision", selection: $ocrProvider)
                if ocrProvider.isEmpty {
                    Picker("Offline OCR", selection: ocrSettings.$mode) {
                        ForEach(ImageTextRecognition.Mode.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.fixedSize()
                }
                Toggle("Append OCR", isOn: $continuous)
                Toggle("Copy OCR Result", isOn: $autoCopy)
            }
            .toggleStyle(.checkbox)
            .disabled(recognizing)
            if recognizing {
                HStack {
                    ProgressView().controlSize(.small).accessibilityLabel("Recognizing text")
                    Button("Cancel Recognition") { cancelRecognition() }
                }
            } else if let fileRetry, fileRetry.matches(text, processing: processing) {
                Button(LocalizedStringKey(fileRetry.retryFailedOnly ? "Retry Failed Images" : "Retry Recognition"),
                       systemImage: "arrow.clockwise") { recognizeFiles(fileRetry) }
            }
            sourceEditor
                .font(.body)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                .accessibilityLabel("Text to translate")
                .disabled(recognizing)
                .frame(minHeight: 140)
            WrappingControls {
                TranslationAction(text: text, presentationID: presentationID)
                if #available(macOS 15.0, *) {
                    Button("Translation Workspace…") { translator = true }
                }
                SpeechActions(text: text)
                    .buttonStyle(.borderedProminent)
                Button("Copy Text", systemImage: "doc.on.doc") {
                    messages = [copyToClipboard(text, to: clipboard) ? "Text copied." : "The recognized text could not be written to the clipboard."]
                }
                .disabled(text.isEmpty)
            }
            WrappingControls {
                Button("Look Up…", systemImage: "text.book.closed") {
                    dictionary = DictionaryLookup.Request(term: highlighted ?? text)
                }
                if #available(macOS 15.0, *) {
                    Button("Translate Original Image…", systemImage: "photo") { imageTranslator = true }
                    Button("Compare Services…", systemImage: "rectangle.split.2x1") { comparison = true }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private static func pickImages() -> [URL] {
        let picker = NSOpenPanel()
        picker.title = NavewayPreferences.shared.text("Select Images to Recognize")
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        return picker.runModal() == .OK ? picker.urls : []
    }

    private func selectImages() {
        let urls = chooseImages()
        guard !urls.isEmpty else { return }
        recognizeFiles(TextPageOCRFiles(urls, processing: processing, text: text, append: continuous))
    }

    private func recognizeFiles(_ files: TextPageOCRFiles) {
        guard files.matches(text, processing: processing) else { return }
        recognize(files: files) { try await files.processing.recognize(files.files) }
    }

    private func recognizeClipboard() {
        do {
            let image = try ImageTextRecognition.ClipboardImage(from: clipboard)
            let selected = processing
            recognize(imageRevision: image.revision) {
                let output = try await selected.recognize(image.data)
                return ImageTextRecognition.Batch(outputs: [output])
            }
        } catch {
            messages = [LocalizedStringKey(error.rawValue)]
        }
    }

    private func selectRegion() {
        guard NavewayPermission.hasScreenCaptureAccess() else {
            messages = ["Allow screen recording for Naveway in System Settings, then reopen the app."]
            return
        }
        let selected = processing
        recognize {
            guard let capture = try await captureRegion() else { return nil }
            let output = try await selected.recognize(capture)
            return ImageTextRecognition.Batch(outputs: [output])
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

    private func cancelRecognition() {
        fileRetry = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognizing = false
    }

    private func recognize(files: TextPageOCRFiles? = nil, imageRevision: Int? = nil,
                           load: @escaping @MainActor () async throws -> ImageTextRecognition.Batch?) {
        guard !recognizing else { return }
        fileRetry = nil
        recognizing = true
        messages = []
        let selectedAtStart = inbox.revision
        let original = text
        let prefix = files?.prefix ?? (continuous ? original : "")
        let clipboardRevision = autoCopy ? (imageRevision ?? clipboard.changeCount) : nil
        recognitionTask = Task {
            defer {
                if !Task.isCancelled, inbox.acceptsOCR(startedAt: selectedAtStart) {
                    recognizing = false
                    recognitionTask = nil
                }
            }
            do {
                guard let batch = try await load(), !Task.isCancelled,
                      inbox.acceptsOCR(startedAt: selectedAtStart), text == original else { return }
                if let files, !files.matches(text, processing: processing) { return }
                messages = batch.applyToTextPage(&text, appendingTo: prefix, clipboardRevision: clipboardRevision, board: clipboard)
                if var files, !batch.failures.isEmpty {
                    files.update(after: batch, text: text)
                    fileRetry = files
                }
            } catch {
                if !Task.isCancelled, inbox.acceptsOCR(startedAt: selectedAtStart) {
                    messages = [BobServiceMessage(error.localizedDescription).label]
                }
            }
        }
    }
}
