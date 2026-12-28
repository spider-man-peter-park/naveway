import Foundation
import NaturalLanguage
import SwiftUI

enum BobWorkflowServices {
    static func available(_ kind: BobPluginKind, store: BobPluginStore = .shared) async throws -> [BobService] {
        try await store.list().filter { $0.enabled && $0.package.info.category == kind }
    }

    static func translationIdentity(for service: BobService) -> TranslationComparisonService.Identity {
        .init(id: "bob." + service.id, title: service.package.info.name)
    }

    static func translationAdapters(store: BobPluginStore = .shared,
                                    executable: URL? = Bundle.main.executableURL) async throws -> [TranslationComparisonService] {
        try await available(.translate, store: store).map { service in
            let id = service.id
            let version = service.package.info.version
            let installationID = service.installationID
            let usesBobTarget = !BundledServices.all.contains { $0.id == id }
            return TranslationComparisonService(identity: translationIdentity(for: service)) { request, progress in
                var job = try await store.runnable(id: id, kind: .translate, version: version)
                guard job.service.installationID == installationID else {
                    throw BobPluginFailure("The selected plugin changed. Reload the available services.")
                }
                job.text = request.text
                job.from = request.sourceLanguage ?? "auto"
                job.to = request.targetLanguage
                job.detectFrom = detected(request.text, source: request.sourceLanguage)
                job.automaticallySelectedTarget = usesBobTarget && request.automaticallySelectedTarget
                let reply = try await BobPluginRunner.invoke(job, executable: executable, onProgress: progress)
                guard let text = reply.text else { throw BobPluginFailure("The plugin returned no translation.") }
                return TranslationComparisonPayload(text: text, detectedSourceLanguage: reply.sourceLanguage ?? job.detectFrom,
                                                    reportedTargetLanguage: reply.targetLanguage, format: reply.format ?? .plain,
                                                    dictionary: reply.dictionary, reasoning: reply.reasoning,
                                                    markdownSource: reply.format == .markdown ? BobMarkdownSource(job.service) : nil)
            }
        }
    }

    static func recognize(_ data: Data, with id: String, language: TranslationLanguage? = nil, layout: BobOCRLayout.TextStyle = .lines,
                          store: BobPluginStore = .shared,
                          executable: URL? = Bundle.main.executableURL) async throws -> String {
        let positioned = layout == .local ? try await store.positionedOCRServices(executable: executable, only: id).first : nil
        let prepared = try await recognitionJob(data, id: id, language: language, version: positioned?.package.info.version, store: store)
        var job = prepared.job
        if let positioned, positioned.installationID != job.service.installationID {
            throw BobPluginFailure("The selected plugin changed. Reload the available services.")
        }
        if layout == .provider || positioned != nil { job.wantsOCRLayout = true }
        let reply = try await BobPluginRunner.invoke(job, executable: executable)
        let text: String?
        if layout == .local, let positions = reply.ocrLayout {
            text = prepared.input.positionsInOriginalImage(positions).reconstructedText
        } else {
            text = layout == .provider ? reply.ocrLayout?.textByParagraph : reply.text
        }
        guard let output = text, layout == .lines || !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BobPluginFailure("The plugin returned no recognized text.")
        }
        return output
    }

    static func recognizeLayout(_ data: Data, with service: BobService, language: TranslationLanguage,
                                store: BobPluginStore = .shared, executable: URL? = Bundle.main.executableURL) async throws -> BobOCRLayout {
        guard service.package.supportsOCRBounds == true else { throw BobPluginFailure("The selected plugin does not provide OCR positions.") }
        let prepared = try await recognitionJob(data, id: service.id, language: language,
                                                version: service.package.info.version, store: store)
        var job = prepared.job
        guard job.service.installationID == service.installationID else {
            throw BobPluginFailure("The selected plugin changed. Reload the available services.")
        }
        job.wantsOCRLayout = true
        let reply = try await BobPluginRunner.invoke(job, executable: executable)
        guard let layout = reply.ocrLayout else { throw BobPluginFailure("The selected plugin did not return OCR positions.") }
        return prepared.input.positionsInOriginalImage(layout)
    }

    private static func recognitionJob(_ data: Data, id: String, language: TranslationLanguage?, version: String? = nil,
                                       store: BobPluginStore) async throws -> (job: BobJob, input: BobOCRImageInput) {
        var job = try await store.runnable(id: id, kind: .ocr, version: version)
        if let language {
            job.detectFrom = language.rawValue
            // Volcengine detects the OCR language automatically, including when the translation source is explicit.
            if id != BundledServices.volcengineOCR.id { job.from = language.rawValue }
        }
        let input = try BobOCRImageInput(data, serviceID: id)
        input.apply(to: &job)
        return (job, input)
    }

    static func recognizeFiles(_ urls: [URL], with id: String, language: TranslationLanguage? = nil,
                               layout: BobOCRLayout.TextStyle = .lines) async throws -> ImageTextRecognition.Batch {
        try await recognizeFiles(ImageTextRecognition.FileBatch(urls), with: id, language: language,
                                 layout: layout)
    }

    static func recognizeFiles(_ files: ImageTextRecognition.FileBatch, with id: String, language: TranslationLanguage?,
                               layout: BobOCRLayout.TextStyle) async throws -> ImageTextRecognition.Batch {
        try await files.recognize { url in
            guard let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= BobOCRImageInput.fileLimit else {
                throw BobPluginFailure("This image exceeds the 8 MB plugin limit.")
            }
            let input = try Data(contentsOf: url, options: .mappedIfSafe)
            let text = try await recognize(input, with: id, language: language, layout: layout)
            return .init(text: text)
        }
    }

    static func speech(_ text: String, language: String?, with id: String, store: BobPluginStore = .shared,
                       executable: URL? = Bundle.main.executableURL) async throws -> Data {
        var job = try await store.runnable(id: id, kind: .tts)
        job.text = text
        job.detectFrom = detected(text, source: language)
        let reply = try await BobPluginRunner.invoke(job, executable: executable)
        guard let data = reply.audio, !data.isEmpty else { throw BobPluginFailure("The plugin returned no audio.") }
        return data
    }

    private static func detected(_ text: String, source: String?) -> String {
        if let source, source != "auto" { return source }
        return NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? "en"
    }
}

struct BobWorkflowPicker: View {
    let kind: BobPluginKind
    let title: String
    let nativeName: String
    @Binding var selection: String
    @Environment(\.locale) private var locale
    var showsPickerWithoutPlugins = false
    var menuHelp: LocalizedStringKey?
    var store: BobPluginStore = .shared
    @ViewState private var plugins: [BobService] = []
    @ViewState private var revision = 0
    @ViewState private var problem = ""

    var body: some View {
        HStack(spacing: 4) {
            if showsPickerWithoutPlugins || !plugins.isEmpty || !selection.isEmpty {
                let choices = plugins.map(BobWorkflowServices.translationIdentity)
                    + [.init(id: "", title: NavewayPreferences.shared.text(nativeName))]
                Picker(LocalizedStringKey(title), selection: $selection) {
                    Text(LocalizedStringKey(nativeName)).tag("")
                    ForEach(plugins) { plugin in
                        BobWorkflowServices.translationIdentity(for: plugin)
                            .choiceLabel(among: choices, locale: locale).tag(plugin.id)
                    }
                    if !selection.isEmpty && !plugins.contains(where: { $0.id == selection }) {
                        Text("Unavailable · \(selection)").tag(selection)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .help(selectedLabel(among: choices))
            }
            if !problem.isEmpty { Text(BobServiceMessage(problem).label).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: revision) {
            do { plugins = try await BobWorkflowServices.available(kind, store: store); problem = "" }
            catch { problem = error.localizedDescription }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in revision += 1 }
    }

    private func selectedLabel(among choices: [TranslationComparisonService.Identity]) -> Text {
        if let menuHelp { return Text(menuHelp) }
        if selection.isEmpty { return Text(LocalizedStringKey(nativeName)) }
        guard let plugin = plugins.first(where: { $0.id == selection }) else {
            return Text("Unavailable · \(selection)")
        }
        return BobWorkflowServices.translationIdentity(for: plugin).choiceLabel(among: choices, locale: locale)
    }
}
