import ImageIO
import SwiftUI
import Translation
import UniformTypeIdentifiers
import Vision

struct ImageTranslationPage: Sendable {
    let raster: ImageTranslationRaster
    var image: CGImage { raster.preview }

    static func load(_ url: URL) throws -> Self {
        try load(CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    static func load(_ data: Data) throws -> Self {
        try load(CGImageSourceCreateWithData(data as CFData, nil))
    }

    private static func load(_ source: CGImageSource?) throws -> Self {
        try Task.checkCancellation()
        guard let source, let raster = ImageTranslationRaster(from: source) else {
            throw ImageTranslationError.unreadable
        }
        try Task.checkCancellation()
        return Self(raster: raster)
    }

    func recognize(source: TranslationLanguage) async throws -> [ImageTranslationRegion] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let choice = supported.first(where: {
            $0 == source.rawValue || $0.hasPrefix(source.rawValue + "-")
        })
        if let choice {
            request.recognitionLanguages = [choice]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        if let recovered = try await ImageTextRecognition.performWithPositions(request, on: image, positions: .lines,
                                                                               language: choice == nil ? nil : source) {
            guard let lines = recovered.physicalLines() else { throw ImageTranslationError.noText }
            return lines.enumerated().map { index, line in
                ImageTranslationRegion(id: String(index), source: line.text, bounds: line.bounds)
            }
        }
        try Task.checkCancellation()
        let regions = (request.results ?? []).enumerated().compactMap { index, observation -> ImageTranslationRegion? in
            guard let source = observation.topCandidates(1).first?.string, !source.isEmpty else { return nil }
            return ImageTranslationRegion(id: String(index), source: source, bounds: observation.boundingBox)
        }
        guard !regions.isEmpty else { throw ImageTranslationError.noText }
        return regions
    }

    func pluginImage(for service: BobService) throws -> Data {
        if service.id == BundledServices.tencentImageOCR.id { return try BobOCRImageInput.imageTranslationData(image) }
        try Task.checkCancellation()
        let output = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw ImageTranslationError.encodeOCRInputFailed
        }
        // Encode exactly the displayed orientation without carrying over source metadata.
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw ImageTranslationError.encodeOCRInputFailed }
        try Task.checkCancellation()
        return output as Data
    }

    func recognizeForOverlay(source: TranslationLanguage, plugin: BobService?, store: BobPluginStore = .shared,
                             executable: URL? = Bundle.main.executableURL) async throws -> ImageTranslationRecognition {
        try Task.checkCancellation()
        let recognized: ImageTranslationRecognition
        if let plugin {
            let layout = try await BobWorkflowServices.recognizeLayout(pluginImage(for: plugin), with: plugin, language: source,
                                                                       store: store, executable: executable)
            recognized = ImageTranslationRecognition(layout: layout)
        } else {
            recognized = try await ImageTranslationRecognition(regions: recognize(source: source), hasUnpositionedText: false)
        }
        guard !recognized.regions.isEmpty else { throw ImageTranslationError.noOCRPositions }
        return recognized
    }
}

enum ImageTranslationError: LocalizedError {
    case unreadable
    case noText
    case noTranslation
    case renderFailed
    case encodeOCRInputFailed
    case noOCRPositions

    var errorDescription: String? {
        switch self {
        case .unreadable: "This image could not be read."
        case .noText: "No text was recognized in this image."
        case .noTranslation: "The service returned no translated text."
        case .renderFailed: "The translated image could not be rendered."
        case .encodeOCRInputFailed: "The image could not be prepared for OCR."
        case .noOCRPositions: "The selected plugin returned no text with valid positions."
        }
    }
}

enum ImageTranslationRecovery {
    case chooseImage
    case reloadServices
    case recognize
    case translate(ImageTranslationRecognition)
    case hostedImage
    case save

    var title: LocalizedStringKey {
        switch self {
        case .chooseImage: "Choose Another Image…"
        case .reloadServices: "Reload Services"
        case .recognize: "Retry Recognition"
        case .translate: "Retry Translation"
        case .hostedImage: "Retry Image Translation"
        case .save: "Save Again…"
        }
    }

    var offersSettings: Bool {
        switch self {
        case .chooseImage, .save: false
        default: true
        }
    }

    func isAvailable(canTranslate: Bool, hasResult: Bool) -> Bool {
        switch self {
        case .chooseImage, .reloadServices: true
        case .save: hasResult
        case .recognize, .translate, .hostedImage: canTranslate
        }
    }

    var recognizedText: String? {
        guard case .translate(let recognition) = self, !recognition.regions.isEmpty else { return nil }
        return recognition.regions.map(\.source).joined(separator: "\n")
    }
}

struct ImageTranslationFailure {
    let message: LocalizedStringResource
    let recovery: ImageTranslationRecovery

    init(_ message: LocalizedStringResource, recovery: ImageTranslationRecovery) {
        self.message = message
        self.recovery = recovery
    }

    init?(_ error: Error, recovery: ImageTranslationRecovery) {
        guard !(error is CancellationError) else { return nil }
        self.init(LocalizedStringResource(translationError: error), recovery: recovery)
    }
}

struct ImageTranslationRecoveryControls: View {
    let issue: ImageTranslationFailure
    let usesExternalOCR: Bool
    let canTranslate: Bool
    let hasResult: Bool
    let recover: (ImageTranslationRecovery) -> Void
    let copy: (String) -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { TranslationMessageView(message: issue.message).textSelection(.enabled) } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            .fixedSize(horizontal: false, vertical: true)
            Group {
                switch issue.recovery {
                case .translate:
                    Text("Retrying will reuse the recognized text without sending the image again.")
                case .hostedImage,
                     .recognize where usesExternalOCR:
                    Text("Retrying will send the image to the selected service again.")
                default:
                    EmptyView()
                }
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(issue.recovery.title) { recover(issue.recovery) }
                    .disabled(!issue.recovery.isAvailable(canTranslate: canTranslate, hasResult: hasResult))
                if case .translate = issue.recovery {
                    Button("Copy Recognized Text") {
                        if let text = issue.recovery.recognizedText { copy(text) }
                    }
                }
                if issue.recovery.offersSettings {
                    Button("Translation Settings…", action: openSettings)
                }
            }
        }
    }
}

@available(macOS 15.0, *)
struct ImageTranslationWorkspace: View {
    static let sceneID = "captured-image-translation"

    let initialImage: Data?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @AppStorage("translation.image.source") private var source: TranslationLanguage = .english
    @AppStorage("translation.image.target") private var target: TranslationLanguage = .chinese
    @ViewState private var page: ImageTranslationPage?
    @ViewState private var load: Task<Void, Never>?
    @ViewState private var operationID: UUID?
    @ViewState private var config: TranslationSession.Configuration?
    @ViewState private var translation: Translation?
    @ViewState private var result: ImageTranslationOutput?
    @ViewState private var exporter = ImageTranslationExport()
    @ViewState private var saveFeedback: LocalizedStringResource?
    @ViewState private var zoom = 1
    @ViewState private var showTranslation = true
    @ViewState private var message: LocalizedStringResource?
    @ViewState private var failure: ImageTranslationFailure?
    @ViewState private var serviceFailure: ImageTranslationFailure?
    @ViewState private var ocrProviders: [BobService] = []
    @ViewState private var ocrProvider = ""
    @ViewState private var imageProviders: [BobService] = []
    @ViewState private var textProviders: [TranslationComparisonService] = []
    @ViewState private var service: ServiceChoice = .apple
    @ViewState private var imageTarget = ""
    @ViewState private var providersRevision = 0

    private struct Translation {
        let id = UUID()
        let recognition: ImageTranslationRecognition
    }

    private enum ServiceChoice: Hashable {
        case apple
        case deepL(TranslationProvider)
        case plugin(String)
        case hosted(String)

        var usesHostedImage: Bool { if case .hosted = self { return true }; return false }
    }

    private var busy: Bool { operationID != nil || translation != nil || exporter.isSaving }
    private var selectedImageProvider: BobService? {
        guard case .hosted(let id) = service else { return nil }
        return imageProviders.first { $0.id == id }
    }
    private var imageTargets: [String] { selectedImageProvider?.package.imageTranslationTargets ?? [] }
    private var serviceAvailable: Bool {
        switch service {
        case .apple, .deepL: true
        case .plugin(let id): textProviders.contains { $0.identity.id == id }
        case .hosted: selectedImageProvider != nil
        }
    }
    private var canTranslate: Bool {
        guard page != nil, serviceAvailable else { return false }
        if service.usesHostedImage { return imageTargets.contains(imageTarget) }
        return source != target && (ocrProvider.isEmpty || ocrProviders.contains { $0.id == ocrProvider })
    }

    init(initialImage: Data? = nil) {
        self.initialImage = initialImage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Choose Image…", systemImage: "photo", action: chooseImage).fixedSize()
                if !service.usesHostedImage {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            languagePicker("Source", selection: $source)
                            languagePicker("Target", selection: $target)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        HStack(spacing: 6) {
                            languagePicker("Source", selection: $source)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                            languagePicker("Target", selection: $target)
                        }
                        .labelsHidden()
                    }
                } else {
                    LabeledContent("Source") { Text("Automatic") }.fixedSize()
                    Picker("Target", selection: $imageTarget) {
                        ForEach(imageTargets, id: \.self) { code in
                            Text(locale.localizedString(forIdentifier: code) ?? code).tag(code)
                        }
                        if !imageTargets.contains(imageTarget) { Text("Unavailable").tag(imageTarget) }
                    }.frame(maxWidth: 260)
                }
                Button("Translate") {
                    startTranslation(useSelectedServices: true)
                }.disabled(!canTranslate).fixedSize()
            }
            .disabled(busy)
            HStack {
                Picker("Image Translation Service", selection: $service) {
                    let choices = TranslationProvider.allCases.filter { $0 != .apple }.map(BuiltInComparisonServices.identity)
                        + [.init(id: "", title: NavewayPreferences.shared.text("Apple Translation"))] + textProviders.map(\.identity)
                        + imageProviders.map(BobWorkflowServices.translationIdentity)
                    Text("Apple Translation").tag(ServiceChoice.apple)
                    Text(verbatim: TranslationProvider.deepLFree.rawValue).tag(ServiceChoice.deepL(.deepLFree))
                    Text(verbatim: TranslationProvider.deepLPro.rawValue).tag(ServiceChoice.deepL(.deepLPro))
                    ForEach(textProviders, id: \.identity.id) { provider in
                        provider.identity.choiceLabel(among: choices, locale: locale).tag(ServiceChoice.plugin(provider.identity.id))
                    }
                    ForEach(imageProviders) { provider in
                        BobWorkflowServices.translationIdentity(for: provider)
                            .choiceLabel(among: choices, locale: locale).tag(ServiceChoice.hosted(provider.id))
                    }
                    if !serviceAvailable { Text("Unavailable").tag(service) }
                }.frame(maxWidth: 360, alignment: .leading)
                if service != .apple {
                    Text(LocalizedStringKey(service.usesHostedImage
                        ? "The selected service receives the image when you click Translate."
                        : "The selected service receives the recognized text when you click Translate."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.disabled(busy)
            if !service.usesHostedImage && (!ocrProviders.isEmpty || !ocrProvider.isEmpty) {
                HStack {
                    Picker("OCR service", selection: $ocrProvider) {
                        Text("Apple Vision").tag("")
                        let choices = ocrProviders.map(BobWorkflowServices.translationIdentity) + [.init(id: "", title: "Apple Vision")]
                        ForEach(ocrProviders) { provider in
                            BobWorkflowServices.translationIdentity(for: provider)
                                .choiceLabel(among: choices, locale: locale).tag(provider.id)
                        }
                        if !ocrProvider.isEmpty && !ocrProviders.contains(where: { $0.id == ocrProvider }) {
                            Text("Unavailable").tag(ocrProvider)
                        }
                    }.frame(maxWidth: 360, alignment: .leading)
                    if !ocrProvider.isEmpty {
                        Text("The selected OCR service receives the image when you start translation.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(busy)
            }
            if let page {
                GeometryReader { geometry in
                    preview(page, available: geometry.size)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                imageControls(page)
                if let result {
                    HStack {
                        if !result.sourceText.isEmpty {
                            Button("Copy Original Text") { copyToClipboard(result.sourceText) }
                        }
                        TranslationCopyMenu(text: result.copyText, primaryTitle: "Copy Translation")
                        Spacer()
                        Button("Save Translated PNG…") { save(result) }.disabled(busy)
                    }
                }
            } else {
                ContentUnavailableView("Choose an Image with Text", systemImage: "photo")
            }
            if !busy, let issue = failure ?? serviceFailure {
                ImageTranslationRecoveryControls(issue: issue, usesExternalOCR: !ocrProvider.isEmpty,
                    canTranslate: canTranslate, hasResult: result != nil, recover: recover,
                    copy: { copyToClipboard($0) }, openSettings: { NavewaySettingsWindow.shared.showTranslation() })
            }
            if let message {
                TranslationMessageView(message: message).foregroundStyle(.secondary)
            }
            if case .overlay(let overlay) = result, overlay.hasClippedText {
                Text("Some translations did not fit. Use Copy Translation for the full text.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if exporter.isSaving {
                    ProgressView().controlSize(.small)
                    Text("Saving translated image…")
                    Button("Cancel Save", action: exporter.cancel).keyboardShortcut(.cancelAction)
                } else if busy {
                    ProgressView().controlSize(.small)
                    Button("Cancel", action: cancelWork)
                }
                if let saveFeedback {
                    Text(saveFeedback).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Spacer()
                if !exporter.isSaving {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 650, minHeight: 520)
        .interactiveDismissDisabled(exporter.isSaving)
        .translationTask(config) { [translation] session in
            guard let run = translation else { return }
            do {
                let requests = run.recognition.regions.map {
                    TranslationSession.Request(sourceText: $0.source, clientIdentifier: $0.id)
                }
                let responses = try await session.translations(from: requests)
                try Task.checkCancellation()
                let translated = ImageTranslationResult(regions: run.recognition.regions, responses: responses.map {
                    (id: $0.clientIdentifier, text: $0.targetText)
                })
                guard self.translation?.id == run.id else { return }
                try await showOverlay(translated, recognition: run.recognition)
                self.translation = nil
            } catch {
                guard !Task.isCancelled, self.translation?.id == run.id else { return }
                failure = ImageTranslationFailure(error, recovery: .translate(run.recognition))
                self.translation = nil
            }
        }
        .onChange(of: source) { resetTranslation() }
        .onChange(of: target) { resetTranslation() }
        .onChange(of: ocrProvider) { resetTranslation() }
        .onChange(of: service) {
            selectImageTarget()
            resetTranslation()
        }
        .onChange(of: imageTarget) { resetTranslation() }
        .onDisappear(perform: cancelWork)
        .task(id: providersRevision) {
            do {
                let hosted = try await BobWorkflowServices.available(.imageTranslate)
                let providers = try await BobPluginStore.shared.positionedOCRServices(executable: Bundle.main.executableURL)
                let textProviders = try await BobWorkflowServices.translationAdapters()
                try Task.checkCancellation()
                ocrProviders = providers
                imageProviders = hosted
                self.textProviders = textProviders
                selectImageTarget()
                serviceFailure = nil
            } catch is CancellationError { return }
            catch {
                if !Task.isCancelled { serviceFailure = ImageTranslationFailure(error, recovery: .reloadServices) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in
            providersRevision += 1
        }
        .task {
            if let initialImage, page == nil, !busy {
                loadImage({ try ImageTranslationPage.load(initialImage) }, translateAfterLoad: true)
            }
        }
    }

    private func recover(_ action: ImageTranslationRecovery) {
        guard !busy, action.isAvailable(canTranslate: canTranslate, hasResult: result != nil) else { return }
        switch action {
        case .chooseImage:
            chooseImage()
        case .reloadServices:
            failure = nil
            serviceFailure = nil
            providersRevision += 1
        case .recognize, .hostedImage:
            startTranslation(useSelectedServices: true)
        case .translate(let recognition):
            startTranslation(useSelectedServices: true, reusing: recognition)
        case .save:
            if let result { save(result) }
        }
    }

    private func languagePicker(_ title: LocalizedStringKey, selection: Binding<TranslationLanguage>) -> some View {
        Picker(title, selection: selection) {
            ForEach(TranslationLanguage.allCases) { Text($0.title(in: locale)).tag($0) }
        }
        .help(Text(selection.wrappedValue.title(in: locale)))
    }

    private func imageControls(_ page: ImageTranslationPage) -> some View {
        let output = result?.exportImage ?? page.raster.output
        let reduced = if case .hosted(let hosted) = result { hosted.reduced } else { page.raster.reduced }
        return HStack(spacing: 8) {
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom / 2) }
                .labelStyle(.iconOnly).disabled(zoom == 1).help("Zoom Out")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = min(8, zoom * 2) }
                .labelStyle(.iconOnly).disabled(zoom == 8).help("Zoom In")
            Button("Fit Image") { zoom = 1 }.disabled(zoom == 1)
            if zoom > 1 { Text(verbatim: "\(zoom)×").monospacedDigit() }
            Spacer()
            if result != nil {
                Picker("View", selection: $showTranslation) {
                    Text("Original").tag(false)
                    Text("Translated").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
            }
            if reduced {
                Text("Reduced to \(output.width) × \(output.height) pixels")
            } else {
                Text("\(output.width) × \(output.height) pixels")
            }
        }
        .font(.callout)
    }

    private func preview(_ page: ImageTranslationPage, available: CGSize) -> some View {
        let displayed = showTranslation ? result : nil
        let image = displayed?.image ?? page.image
        let dimensions = displayed?.exportImage ?? page.raster.output
        let width = CGFloat(dimensions.width)
        let height = CGFloat(dimensions.height)
        let scale = max(0, min(available.width / width, available.height / height)) * CGFloat(zoom)
        return ScrollView([.horizontal, .vertical]) {
            Image(decorative: image, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: width * scale, height: height * scale)
                .frame(minWidth: max(0, available.width), minHeight: max(0, available.height))
                .accessibilityLabel(LocalizedStringKey(displayed == nil ? "Original image" : "Image with translated text"))
                .accessibilityValue(Text(verbatim: displayed?.copyText ?? result?.sourceText ?? ""))
        }
        .defaultScrollAnchor(.center)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadImage({ try ImageTranslationPage.load(url) }, translateAfterLoad: false)
    }

    private func loadImage(_ decode: @escaping @Sendable () throws -> ImageTranslationPage,
                           translateAfterLoad: Bool) {
        page = nil
        zoom = 1
        resetTranslation()
        perform(recovery: .chooseImage) {
            let operation = Task.detached(priority: .userInitiated) { try decode() }
            let image = try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                operation.cancel()
            }
            try Task.checkCancellation()
            page = image
            if translateAfterLoad, source != target {
                load = nil
                operationID = nil
                startTranslation(useSelectedServices: false)
            }
        }
    }

    private func resetTranslation() {
        cancelWork()
        result = nil
        saveFeedback = nil
        message = nil
        failure = nil
    }

    private func cancelWork() {
        load?.cancel()
        load = nil
        operationID = nil
        if translation != nil { config = nil }
        translation = nil
    }

    private func perform(recovery: ImageTranslationRecovery, _ work: @escaping @MainActor () async throws -> Void) {
        let id = UUID()
        operationID = id
        load = Task {
            defer {
                if operationID == id {
                    operationID = nil
                    load = nil
                }
            }
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                if !Task.isCancelled, operationID == id {
                    failure = ImageTranslationFailure(error, recovery: recovery)
                }
            }
        }
    }

    private func selectImageTarget() {
        guard let fallback = imageTargets.first, !imageTargets.contains(imageTarget) else { return }
        imageTarget = imageTargets.contains(target.rawValue) ? target.rawValue : fallback
    }

    private func startTranslation(useSelectedServices: Bool, reusing recognition: ImageTranslationRecognition? = nil) {
        guard let page else { return }
        resetTranslation()
        let choice = useSelectedServices ? service : .apple
        let textService: ImageTranslationTextService?
        switch choice {
        case .apple:
            textService = nil
        case .deepL(let provider):
            textService = .deepL(provider)
        case .plugin(let id):
            guard let provider = textProviders.first(where: { $0.identity.id == id }) else {
                failure = ImageTranslationFailure("The selected plugin is unavailable.", recovery: .reloadServices)
                return
            }
            textService = .plugin(provider)
        case .hosted:
            guard let selectedImageProvider, imageTargets.contains(imageTarget) else {
                failure = ImageTranslationFailure("The selected plugin is unavailable.", recovery: .reloadServices)
                return
            }
            startHostedTranslation(page, service: selectedImageProvider, target: imageTarget)
            return
        }
        let selectedPlugin = useSelectedServices ? ocrProviders.first { $0.id == ocrProvider } : nil
        if useSelectedServices, !ocrProvider.isEmpty, selectedPlugin == nil {
            failure = ImageTranslationFailure("The selected plugin is unavailable.", recovery: .reloadServices)
            return
        }
        let selectedSource = source
        let selectedTarget = target
        if let recognition {
            translate(recognition, with: textService, source: selectedSource, target: selectedTarget)
            return
        }
        perform(recovery: .recognize) {
            let operation = Task.detached(priority: .userInitiated) {
                try await page.recognizeForOverlay(source: selectedSource, plugin: selectedPlugin)
            }
            let recognition = try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                operation.cancel()
            }
            try Task.checkCancellation()
            translate(recognition, with: textService, source: selectedSource, target: selectedTarget)
        }
    }

    private func translate(_ recognition: ImageTranslationRecognition, with textService: ImageTranslationTextService?,
                           source selectedSource: TranslationLanguage, target selectedTarget: TranslationLanguage) {
        if let textService {
            perform(recovery: .translate(recognition)) {
                let translated = try await textService.translate(recognition, source: selectedSource, target: selectedTarget)
                try Task.checkCancellation()
                try await showOverlay(translated, recognition: recognition)
            }
        } else {
            translation = Translation(recognition: recognition)
            let inputLanguage = Locale.Language(identifier: selectedSource.rawValue)
            let outputLanguage = Locale.Language(identifier: selectedTarget.rawValue)
            if config?.source == inputLanguage, config?.target == outputLanguage { config?.invalidate() }
            else { config = TranslationSession.Configuration(source: inputLanguage, target: outputLanguage) }
        }
    }

    private func startHostedTranslation(_ page: ImageTranslationPage, service: BobService, target: String) {
        perform(recovery: .hostedImage) {
            let operation = Task.detached(priority: .userInitiated) {
                try await BobWorkflowServices.translateImage(page.image, with: service, target: target)
            }
            let hosted = try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                operation.cancel()
            }
            try Task.checkCancellation()
            result = .hosted(hosted)
            showTranslation = true
        }
    }

    private func showOverlay(_ translated: ImageTranslationResult, recognition: ImageTranslationRecognition) async throws {
        guard !translated.translations.isEmpty else { throw ImageTranslationError.noTranslation }
        guard let page else { throw CancellationError() }
        let request = operationID
        let session = translation?.id
        let rendering = Task.detached(priority: .userInitiated) {
            try ImageTranslationPreview(image: page.raster.output, result: translated)
        }
        let overlay = try await withTaskCancellationHandler {
            try await rendering.value
        } onCancel: {
            rendering.cancel()
        }
        try Task.checkCancellation()
        guard request == operationID, session == translation?.id else { throw CancellationError() }
        result = .overlay(overlay)
        showTranslation = true
        switch (recognition.hasUnpositionedText, translated.hasMissingTranslations) {
        case (true, true): message = "Some text was left out because its position or translation was missing."
        case (true, false): message = "Some recognized text had no valid position and was left out."
        case (false, true): message = "The service left some recognized text untranslated."
        case (false, false): message = nil
        }
    }

    private func save(_ result: ImageTranslationOutput) {
        guard !busy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = NavewayPreferences.shared.text("Translated Image") + ".png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        failure = nil
        saveFeedback = nil
        exporter.save(result, to: url) { outcome in
            switch outcome {
            case .success: saveFeedback = "Saved \(url.lastPathComponent)."
            case .failure(is CancellationError): saveFeedback = "Export cancelled."
            case .failure(let error): failure = ImageTranslationFailure(error, recovery: .save)
            }
        }
    }
}
