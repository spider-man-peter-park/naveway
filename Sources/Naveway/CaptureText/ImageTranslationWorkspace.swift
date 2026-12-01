import ImageIO
import SwiftUI
import Translation
import UniformTypeIdentifiers
import Vision

private struct ImageTranslationPage: Sendable {
    let image: CGImage
    static func load(_ url: URL) throws -> Self {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImageTranslationError.unreadable
        }
        try Task.checkCancellation()
        return Self(image: image)
    }

    func recognize(source: TranslationLanguage) throws -> [ImageTranslationRegion] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        if let match = supported.first(where: {
            $0 == source.rawValue || $0.hasPrefix(source.rawValue + "-")
        }) {
            request.recognitionLanguages = [match]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        let regions = (request.results ?? []).enumerated().compactMap { index, observation -> ImageTranslationRegion? in
            guard let source = observation.topCandidates(1).first?.string, !source.isEmpty else { return nil }
            return ImageTranslationRegion(id: String(index), source: source, bounds: observation.boundingBox)
        }
        guard !regions.isEmpty else { throw ImageTranslationError.noText }
        return regions
    }
}

private enum ImageTranslationError: LocalizedError {
    case unreadable
    case noText
    case noTranslation
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: "This image could not be read."
        case .noText: "No text was recognized in this image."
        case .noTranslation: "Apple Translation returned no translated text."
        case .renderFailed: "The translated image could not be rendered."
        }
    }
}

@available(macOS 15.0, *)
struct ImageTranslationWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var source: TranslationLanguage = .english
    @ViewState private var target: TranslationLanguage = .chinese
    @ViewState private var page: ImageTranslationPage?
    @ViewState private var load: Task<Void, Never>?
    @ViewState private var loading = false
    @ViewState private var config: TranslationSession.Configuration?
    @ViewState private var translation: Translation?
    @ViewState private var result: ImageTranslationResult?
    @ViewState private var showTranslation = true
    @ViewState private var message: String?

    private struct Translation {
        let id = UUID()
        let regions: [ImageTranslationRegion]
    }

    private var busy: Bool { loading || translation != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Choose Image…", systemImage: "photo", action: chooseImage)
                languagePicker("Source", selection: $source)
                languagePicker("Target", selection: $target)
                Button("Translate with Apple", action: startTranslation)
                    .disabled(page == nil || source == target)
            }
            .disabled(busy)
            if let page {
                GeometryReader { geometry in
                    let width = CGFloat(page.image.width)
                    let height = CGFloat(page.image.height)
                    let scale = min(geometry.size.width / width, geometry.size.height / height)
                    preview(page, size: CGSize(width: width * scale, height: height * scale))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let result {
                    HStack {
                        Picker("View", selection: $showTranslation) {
                            Text("Original").tag(false)
                            Text("Translated").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        Button("Copy Translation") { copyToClipboard(result.copyText) }
                        Button("Save Translated PNG…") { save(page, result: result) }
                    }
                }
            } else {
                ContentUnavailableView("Choose an Image with Text", systemImage: "photo",
                    description: Text("Read text on this Mac and view its translation over the original image."))
            }
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                }
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 650, minHeight: 520)
        .translationTask(config) { [translation] session in
            guard let run = translation else { return }
            do {
                let requests = run.regions.map {
                    TranslationSession.Request(sourceText: $0.source, clientIdentifier: $0.id)
                }
                let responses = try await session.translations(from: requests)
                try Task.checkCancellation()
                let translated = ImageTranslationResult(regions: run.regions, responses: responses.map {
                    (id: $0.clientIdentifier, text: $0.targetText)
                })
                guard !translated.translations.isEmpty else { throw ImageTranslationError.noTranslation }
                guard self.translation?.id == run.id else { return }
                result = translated
                showTranslation = true
                self.translation = nil
            } catch {
                guard !Task.isCancelled, self.translation?.id == run.id else { return }
                message = error.localizedDescription
                self.translation = nil
            }
        }
        .onChange(of: source) { resetTranslation() }
        .onChange(of: target) { resetTranslation() }
        .onDisappear { load?.cancel() }
    }

    private func languagePicker(_ title: String, selection: Binding<TranslationLanguage>) -> some View {
        Picker(title, selection: selection) {
            ForEach(TranslationLanguage.allCases) { Text($0.title).tag($0) }
        }
        .fixedSize()
    }

    private func preview(_ page: ImageTranslationPage, size: CGSize) -> some View {
        ImageTranslationPreview(image: page.image, result: showTranslation ? result : nil, size: size)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loading = true
        page = nil
        resetTranslation()
        load = Task {
            defer { loading = false }
            let operation = Task.detached(priority: .userInitiated) { try ImageTranslationPage.load(url) }
            do {
                let image = try await withTaskCancellationHandler {
                    try await operation.value
                } onCancel: {
                    operation.cancel()
                }
                try Task.checkCancellation()
                page = image
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func resetTranslation() {
        result = nil
        message = nil
    }

    private func startTranslation() {
        guard let page else { return }
        resetTranslation()
        let selectedSource = source
        let selectedTarget = target
        loading = true
        load = Task {
            defer { loading = false }
            let operation = Task.detached(priority: .userInitiated) { try page.recognize(source: selectedSource) }
            do {
                let regions = try await withTaskCancellationHandler {
                    try await operation.value
                } onCancel: {
                    operation.cancel()
                }
                try Task.checkCancellation()
                translation = Translation(regions: regions)
                let inputLanguage = Locale.Language(identifier: selectedSource.rawValue)
                let outputLanguage = Locale.Language(identifier: selectedTarget.rawValue)
                if config?.source == inputLanguage, config?.target == outputLanguage {
                    config?.invalidate()
                } else {
                    config = TranslationSession.Configuration(source: inputLanguage, target: outputLanguage)
                }
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func save(_ page: ImageTranslationPage, result: ImageTranslationResult) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Translated Image.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let size = CGSize(width: CGFloat(page.image.width), height: CGFloat(page.image.height))
        let renderer = ImageRenderer(content: ImageTranslationPreview(image: page.image, result: result, size: size))
        do {
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw ImageTranslationError.renderFailed
            }
            try png.write(to: url, options: .atomic)
        } catch {
            message = error.localizedDescription
        }
    }
}

private struct ImageTranslationPreview: View {
    let image: CGImage
    let result: ImageTranslationResult?
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: size.width, height: size.height)
            if let result {
                ForEach(result.regions) { region in
                    if let translation = result.translations[region.id] {
                        let frame = region.frame(in: CGRect(origin: .zero, size: size))
                        if !frame.isEmpty {
                            Text(translation)
                                .font(.system(size: max(7, frame.height * 0.78), weight: .medium))
                                .lineLimit(2)
                                .minimumScaleFactor(0.15)
                                .foregroundStyle(.white)
                                .frame(width: frame.width, height: frame.height, alignment: .leading)
                                .background(.black.opacity(0.92))
                                .clipped()
                                .position(x: frame.midX, y: frame.midY)
                        }
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityLabel(result == nil ? "Original image" : "Image with translated text")
    }
}
