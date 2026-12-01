import Foundation
import ImageIO
import NaturalLanguage
import SwiftUI

enum BobWorkflowServices {
    static func available(_ kind: BobPluginKind, store: BobPluginStore = .shared) async throws -> [BobService] {
        try await store.list().filter { $0.enabled && $0.package.info.category == kind }
    }

    static func translationAdapters(store: BobPluginStore = .shared,
                                    executable: URL? = Bundle.main.executableURL) async throws -> [TranslationComparisonService] {
        try await available(.translate, store: store).map { service in
            let id = service.id
            let version = service.package.info.version
            return TranslationComparisonService(identity: .init(id: "bob." + id, title: service.package.info.name)) { request, progress in
                var job = try await store.runnable(id: id, kind: .translate, version: version)
                job.text = request.text
                job.from = request.sourceLanguage ?? "auto"
                job.to = request.targetLanguage
                job.detectFrom = detected(request.text, source: request.sourceLanguage)
                let reply = try await BobPluginRunner.invoke(job, executable: executable, onProgress: progress)
                guard let text = reply.text else { throw BobPluginFailure("The plugin returned no translation.") }
                return TranslationComparisonPayload(text: text, detectedSourceLanguage: reply.sourceLanguage ?? job.detectFrom,
                                                    reportedTargetLanguage: reply.targetLanguage, format: reply.format ?? .plain, dictionary: reply.dictionary)
            }
        }
    }

    static func recognize(_ data: Data, with id: String, store: BobPluginStore = .shared,
                          executable: URL? = Bundle.main.executableURL) async throws -> String {
        var job = try await store.runnable(id: id, kind: .ocr)
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else {
            throw BobPluginFailure("Choose a readable image of up to 8 MB for this OCR service.")
        }
        job.image = data
        job.pixelWidth = width
        job.pixelHeight = height
        let reply = try await BobPluginRunner.invoke(job, executable: executable)
        guard let output = reply.text else { throw BobPluginFailure("The plugin returned no recognized text.") }
        return output
    }

    static func recognizeFiles(_ urls: [URL], with id: String) async throws -> ImageTextRecognition.Batch {
        var batch = ImageTextRecognition.Batch()
        for url in urls {
            try Task.checkCancellation()
            do {
                guard let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= 8 * 1024 * 1024 else {
                    throw BobPluginFailure("This image exceeds the 8 MB plugin limit.")
                }
                let input = try Data(contentsOf: url, options: .mappedIfSafe)
                batch.texts.append(try await recognize(input, with: id))
            } catch is CancellationError { throw CancellationError() }
            catch { batch.failures.append(.init(name: url.lastPathComponent, message: error.localizedDescription)) }
        }
        return batch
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
    @ViewState private var plugins: [BobService] = []
    @ViewState private var revision = 0
    @ViewState private var problem = ""

    var body: some View {
        HStack(spacing: 4) {
            if !plugins.isEmpty || !selection.isEmpty {
                Picker(title, selection: $selection) {
                    Text(nativeName).tag("")
                    ForEach(plugins) { plugin in Text(plugin.package.info.name).tag(plugin.id) }
                    if !selection.isEmpty && !plugins.contains(where: { $0.id == selection }) {
                        Text("Unavailable · " + selection).tag(selection)
                    }
                }.fixedSize()
            }
            if !problem.isEmpty { Text(problem).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: revision) {
            do { plugins = try await BobWorkflowServices.available(kind); problem = "" }
            catch { problem = error.localizedDescription }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in revision += 1 }
    }
}
