import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class QuickOCRWindow: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = QuickOCRWindow(speech: .shared)
    typealias ScreenRecognitionAction = @MainActor (ScreenCapture.Mode, String, TranslationLanguage?) -> Void
    typealias Recognition = @MainActor (QuickOCRConfiguration) async throws -> ImageTextRecognition.Batch

    @Published var text = "" {
        didSet {
            // A retry replaces the whole block, so even a normalization-only edit matters.
            guard !text.utf8.elementsEqual(oldValue.utf8) else { return }
            speech.stop(.quickOCR)
            if !recognizing { forgetPreviousRecognition() }
        }
    }
    @Published private(set) var detail: LocalizedStringKey?
    @Published private(set) var recognizing = false {
        didSet { panel?.working = recognizing }
    }
    @Published var keepsWindowOpen = true {
        didSet { panel?.keepsOpen = keepsWindowOpen }
    }
    @Published private(set) var screenRecognition: ScreenRecognitionAction?
    @Published private(set) var canRetry = false
    @Published private(set) var partialProcessing: OCRProcessing?
    var retryFailedOnly: Bool { partialProcessing == QuickOCRConfiguration(defaults: defaults).processing(for: service) }
    @Published private(set) var copyNotice: LocalizedStringKey?
    @Published var service = "" {
        didSet {
            guard oldValue != service else { return }
            forgetPreviousRecognition()
            if service.isEmpty, let language, !ImageTextRecognition.availableLanguages.contains(language) {
                self.language = nil
            }
        }
    }
    @Published var language: TranslationLanguage? {
        didSet { if language != oldValue { forgetPreviousRecognition() } }
    }

    let speech: SpeechPlayback
    private let defaults: UserDefaults
    private let clipboard: NSPasteboard
    private var panel: QuickToolPanel?
    private var titleBinding: AnyCancellable?
    private var work: Task<Void, Never>?
    private let placement = QuickToolWindowPlacement.ocr
    private var previousRecognition: Recognition?
    private var result = QuickOCRResult()

    init(speech: SpeechPlayback, defaults: UserDefaults = .standard, clipboard: NSPasteboard = .general) {
        self.speech = speech
        self.defaults = defaults
        self.clipboard = clipboard
        super.init()
    }

    func configureScreenRecognition(_ action: @escaping ScreenRecognitionAction) {
        screenRecognition = action
    }

    func present(location: ScriptPanelLocation? = nil) {
        let previous = panel?.frame.origin ?? placement.savedOrigin(in: defaults)
        let createsPanel = panel == nil
        if createsPanel {
            let panel = QuickToolPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                                       styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                       backing: .buffered, defer: false)
            panel.delegate = self
            panel.isReleasedWhenClosed = false
            panel.contentMinSize = CGSize(width: 380, height: 270)
            panel.keepsOpen = keepsWindowOpen
            panel.working = recognizing
            panel.keyboardAction = { [weak self] command in
                guard let self else { return false }
                switch command {
                case .retry: self.retry()
                case .pin: self.keepsWindowOpen.toggle()
                default: return false
                }
                return true
            }
            panel.contentView = NSHostingView(rootView: QuickOCRView(model: self).navewayLocale())
            titleBinding = NavewayPreferences.shared.bindTitle("Quick OCR", to: panel)
            self.panel = panel
        }
        guard let panel else { return }
        if let requested = location ?? (createsPanel ? placement.location(in: defaults) : nil) {
            requested.position(panel, lastOrigin: previous)
        }
        NSApp.activate()
        panel.monitorOutsideClicks()
        panel.makeKeyAndOrderFront(nil)
        placement.remember(panel.frame.origin, in: defaults)
    }

    func dismiss() { panel?.close() }

    func display(text: String, detail: LocalizedStringKey?, location: ScriptPanelLocation? = nil) {
        stop()
        forgetPreviousRecognition()
        service = ""
        language = nil
        self.text = text
        self.detail = detail
        present(location: location)
    }

    func showFailure(_ message: String) {
        forgetPreviousRecognition()
        detail = BobServiceMessage(message).label
        present()
    }

    func recognize(image: Data, service: String = "", language: TranslationLanguage? = nil,
                   target: OCRClipboardTarget? = nil) {
        present()
        beginImage(image, service: service, language: language, target: target)
    }

    private func beginImage(_ image: Data, service: String, language: TranslationLanguage?,
                            target: OCRClipboardTarget? = nil) {
        begin(service: service, language: language, target: target) { configuration in
            let output = try await configuration.processing(for: service).recognize(image, language: language)
            return .init(outputs: [output])
        }
    }

    func recognize(files: [URL], service: String = "", language: TranslationLanguage? = nil) {
        guard !files.isEmpty, files.count <= 128 else {
            forgetPreviousRecognition()
            detail = "Select between 1 and 128 image files in Finder."
            return
        }
        present()
        beginFiles(files, service: service, language: language)
    }

    func beginFiles(_ files: [URL], service: String, language: TranslationLanguage?) {
        var pending: (processing: OCRProcessing, files: ImageTextRecognition.FileBatch)?
        begin(service: service, language: language) { configuration in
            let processing = configuration.processing(for: service)
            // Successful pages from another recognition mode cannot fill gaps in this request.
            let batch: ImageTextRecognition.FileBatch
            if let pending, pending.processing == processing {
                batch = pending.files
            } else {
                batch = .init(files)
                pending = (processing, batch)
            }
            return try await processing.recognize(batch, language: language)
        }
    }

    func chooseImages(service: String, language: TranslationLanguage?) {
        guard let panel else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        picker.beginSheetModal(for: panel) { [weak self] result in
            if result == .OK { self?.recognize(files: picker.urls, service: service, language: language) }
        }
    }

    func recognizeClipboard(service: String, language: TranslationLanguage?) {
        do {
            let image = try ImageTextRecognition.ClipboardImage(from: clipboard)
            beginImage(image.data, service: service, language: language, target: .image(image))
        } catch {
            stop()
            forgetPreviousRecognition()
            detail = LocalizedStringKey(error.rawValue)
        }
    }

    func copyText() {
        copyNotice = copyToClipboard(text, to: clipboard) ? nil : "The recognized text could not be written to the clipboard."
    }

    func stop() {
        work?.cancel()
        work = nil
        recognizing = false
        speech.stop(.quickOCR)
    }

    func retry() {
        guard !recognizing, let previousRecognition else { return }
        speech.stop(.quickOCR)
        run(previousRecognition)
    }

    private func forgetPreviousRecognition() {
        // New input (even a rejected selection) supersedes any outstanding result.
        if recognizing { stop() }
        previousRecognition = nil
        canRetry = false
        partialProcessing = nil
        result = QuickOCRResult()
        copyNotice = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        placement.remember(panel.frame.origin, in: defaults)
        titleBinding = nil
        self.panel = nil
        keepsWindowOpen = true
        service = ""
        language = nil
        stop()
        forgetPreviousRecognition()
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel, panel.isVisible else { return }
        placement.remember(panel.frame.origin, in: defaults)
    }

    func begin(service: String, language: TranslationLanguage?, target: OCRClipboardTarget? = nil,
               _ recognize: @escaping Recognition) {
        stop()
        forgetPreviousRecognition()
        self.service = service
        self.language = language
        previousRecognition = recognize
        canRetry = true
        run(recognize, target: target)
    }

    private func run(_ recognize: @escaping Recognition, target: OCRClipboardTarget? = nil) {
        detail = nil
        copyNotice = nil
        recognizing = true
        let language = self.language
        let configuration = QuickOCRConfiguration(defaults: defaults)
        let destination = configuration.autoCopy ? (target ?? .revision(clipboard.changeCount)) : nil
        work = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let batch = try await recognize(configuration)
                try Task.checkCancellation()
                guard let self else { return }
                self.partialProcessing = !batch.failures.isEmpty && !batch.outputs.isEmpty
                    ? configuration.processing(for: self.service) : nil
                self.detail = batch.failureSummary?.label ?? batch.notice.map { LocalizedStringKey($0) }
                if let output = self.result.merging(batch, into: self.text, append: configuration.append) {
                    self.text = output
                    if let destination, self.defaults.bool(forKey: QuickOCRConfiguration.autoCopyKey) {
                        self.copyNotice = destination.copy(output, to: self.clipboard)
                    }
                    self.speech.readAutomatically(batch.speechText, in: .quickOCR, language: language,
                                                  wasEnabled: configuration.autoRead, defaults: self.defaults)
                } else if self.detail == nil {
                    self.detail = "No text was recognized."
                }
            } catch {
                if !Task.isCancelled { self?.detail = BobServiceMessage(error.localizedDescription).label }
            }
            guard !Task.isCancelled else { return }
            self?.recognizing = false
            self?.work = nil
        }
    }
}

struct QuickOCRResult {
    private var prefix: String?

    mutating func merging(_ batch: ImageTextRecognition.Batch, into text: String, append: Bool) -> String? {
        guard batch.hasNewOutputs else { return nil }
        let block = batch.text
        guard !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Retry replaces the current block, including when a previously missing file now succeeds.
        let initial = prefix ?? (append && !text.isEmpty ? text + "\n\n" : "")
        prefix = initial
        return initial + block
    }
}

enum OCRClipboardTarget {
    case revision(Int)
    case image(ImageTextRecognition.ClipboardImage)

    @MainActor func copy(_ text: String, to board: NSPasteboard) -> LocalizedStringKey? {
        let unchanged = switch self {
        case .revision(let value): board.changeCount == value
        case .image(let input): input.isCurrent(on: board)
        }
        guard unchanged else {
            return "The clipboard changed. Use Copy Text to copy this result."
        }
        return copyToClipboard(text, to: board) ? nil : "The recognized text could not be written to the clipboard."
    }
}

extension ImageTextRecognition.Batch.FailureSummary {
    var label: LocalizedStringKey {
        let message = Text(BobServiceMessage(first.message).label)
        if remaining == 0 { return "\(first.name): \(message)" }
        return "\(first.name): \(message) \(remaining) more failed."
    }

    @MainActor func localized(using prefs: NavewayPreferences) -> String {
        let message = BobServiceMessage(first.message).localized(using: prefs)
        if remaining == 0 {
            return String(format: prefs.text("%@: %@"), locale: prefs.locale, first.name, message)
        }
        return String(format: prefs.text("%@: %@ %lld more failed."), locale: prefs.locale, first.name, message, remaining)
    }
}

struct QuickOCRConfiguration {
    static let modeKey = "ocr.quickMode"
    static let paragraphKey = "ocr.quickParagraphs"
    static let providerParagraphsKey = "ocr.quickProviderParagraphs"
    static let localServiceParagraphsKey = "ocr.quickLocalServiceParagraphs"
    static let appendKey = "ocr.quickAppend"
    static let autoCopyKey = "ocr.quickAutoCopy"

    let mode: ImageTextRecognition.Mode
    let layout: ImageTextRecognition.TextLayout
    let serviceLayout: BobOCRLayout.TextStyle
    let append: Bool
    let autoCopy: Bool
    let autoRead: Bool

    init(defaults: UserDefaults = .standard) {
        mode = defaults.string(forKey: Self.modeKey).flatMap(ImageTextRecognition.Mode.init(rawValue:)) ?? .textAndQR
        layout = defaults.bool(forKey: Self.paragraphKey) ? .paragraphs : .lines
        serviceLayout = .init(provider: defaults.bool(forKey: Self.providerParagraphsKey),
                              local: defaults.bool(forKey: Self.localServiceParagraphsKey))
        append = defaults.bool(forKey: Self.appendKey)
        autoCopy = defaults.bool(forKey: Self.autoCopyKey)
        autoRead = defaults.bool(forKey: SpeechPlayback.automaticKey)
    }
}

struct QuickOCRView: View {
    @ObservedObject var model: QuickOCRWindow
    var showSettings: () -> Void
    var showServices: (String) -> Void
    @Environment(\.locale) private var locale
    private var processingPreferences = OCRProcessingPreferences()
    private var service: String { model.service }
    private var language: TranslationLanguage? { model.language }
    @AppStorage(SpeechPlayback.automaticKey) private var autoRead = false
    @AppStorage(QuickOCRConfiguration.appendKey) private var append = false

    init(model: QuickOCRWindow, showSettings: (() -> Void)? = nil, showServices: ((String) -> Void)? = nil) {
        self.model = model
        self.showSettings = showSettings ?? { NavewaySettingsWindow.shared.showOCR() }
        self.showServices = showServices ?? { NavewaySettingsWindow.shared.showOCR(servicesFor: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            sources.controlSize(.small).disabled(model.recognizing)
            if model.screenRecognition != nil {
                NavewayPermissionNotice(permission: .screenRecording, adaptsToHeight: true)
            }
            HStack {
                BobWorkflowPicker(kind: .ocr, title: "OCR service", nativeName: "Apple Vision",
                                  selection: $model.service, showsPickerWithoutPlugins: true,
                                  menuHelp: "Right-click to manage OCR services.")
                    .labelsHidden()
                    .background(QuickPanelSettingsTarget { showServices(service) })
                Picker("Source Language", selection: $model.language) {
                    Text("Automatic").tag(nil as TranslationLanguage?)
                    ForEach(languages) { option in Text(option.title(in: locale)).tag(Optional(option)) }
                }
                .labelsHidden()
                .help("Source Language")
            }
            .disabled(model.recognizing)
            if !service.isEmpty {
                Text("The selected OCR service receives the images you choose here.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            TextEditor(text: $model.text).accessibilityLabel("Recognized Text")
                .font(.body)
                .frame(minHeight: 54)
                .padding(4)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 5))
                .disabled(model.recognizing)
            OCRNotices(messages: [model.detail, model.copyNotice].compactMap { $0 })
            HStack(spacing: 5) {
                if model.recognizing {
                    ProgressView().controlSize(.small).accessibilityLabel("Recognizing Text")
                    Button("Cancel", action: model.stop)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Button("Copy Text", action: model.copyText).fixedSize()
                        Button("Copy Text", systemImage: "doc.on.doc", action: model.copyText).labelStyle(.iconOnly)
                    }
                    .help("Copy Text")
                    .disabled(model.text.isEmpty)
                    OCRSpeechButton(speech: model.speech, source: .quickOCR, text: model.text, language: language)
                        .labelStyle(.iconOnly)
                    TranslationAction(text: model.text).labelStyle(.titleOnly).fixedSize()
                }
                Spacer(minLength: 0)
                Toggle(isOn: $append) {
                    Label("Append OCR", systemImage: "text.badge.plus").labelStyle(.iconOnly)
                }
                .toggleStyle(.button)
                .tint(.orange)
                .overlay(alignment: .topTrailing) {
                    if append {
                        Image(systemName: "checkmark.circle.fill").font(.caption2)
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
                            .offset(x: 2, y: -3).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .help(LocalizedStringKey(append ? "Append OCR is on. Click to replace the text next time." : "Append OCR is off. Click to keep earlier results."))
                .disabled(model.recognizing)
                QuickPanelPin(keepsOpen: $model.keepsWindowOpen, close: model.dismiss)
                Menu("OCR Options") {
                    let partial = model.partialProcessing == processingPreferences.processing(for: service)
                    Button(LocalizedStringKey(partial ? "Retry Failed Images" : "Retry Recognition"), action: model.retry)
                        .disabled(!model.canRetry)
                    Divider()
                    if service.isEmpty { OCRVisionOptions() }
                    else { OCRServiceOptions() }
                    Divider()
                    QuickOCROptions()
                    Divider()
                    Button("Manage OCR Services…") { showServices(service) }
                    Button("OCR Settings…", action: showSettings)
                }
                .fixedSize()
                .background(QuickPanelSettingsTarget(showSettings: showSettings))
                .help("Right-click for OCR settings.")
                .disabled(model.recognizing)
            }
            .controlSize(.small)
        }
        .padding(14)
        .onChange(of: autoRead) {
            if !autoRead { model.speech.stop(.quickOCR) }
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Recognize Images…", systemImage: "photo.on.rectangle") {
                    model.chooseImages(service: service, language: language)
                }
                Button("Recognize Clipboard Image", systemImage: "clipboard") {
                    model.recognizeClipboard(service: service, language: language)
                }
            }
            if let screenRecognition = model.screenRecognition {
                HStack {
                    Button("Recognize Screen…", systemImage: "viewfinder") {
                        screenRecognition(.region, service, language)
                    }
                    Button("Recognize Window…", systemImage: "macwindow") {
                        screenRecognition(.window, service, language)
                    }
                }
            }
        }
    }

    private var languages: [TranslationLanguage] { service.isEmpty ? ImageTextRecognition.availableLanguages : TranslationLanguage.allCases }
}
