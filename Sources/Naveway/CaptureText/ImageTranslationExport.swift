import CoreGraphics
import Foundation
import Observation

enum ImageTranslationOutput: Sendable {
    case overlay(ImageTranslationPreview)
    case hosted(BobHostedImageTranslation)

    var copyText: String {
        switch self {
        case .overlay(let overlay): overlay.result.copyText
        case .hosted(let hosted): hosted.text
        }
    }

    var sourceText: String {
        switch self {
        case .overlay(let overlay): overlay.result.sourceText
        case .hosted(let hosted): hosted.sourceText
        }
    }

    var image: CGImage {
        switch self {
        case .overlay(let overlay): overlay.image
        case .hosted(let hosted): hosted.image
        }
    }

    var exportImage: CGImage {
        switch self {
        case .overlay(let overlay): overlay.image
        case .hosted(let hosted): hosted.exportImage
        }
    }

    func pngData() throws -> Data {
        switch self {
        case .overlay(let overlay): try overlay.pngData()
        case .hosted(let hosted): try hosted.pngData()
        }
    }
}

@MainActor @Observable
final class ImageTranslationExport {
    private static var active = 0
    static var hasPendingSave: Bool { active > 0 }
    private var writer: Task<Void, Never>?
    var isSaving: Bool { writer != nil }

    func cancel() { writer?.cancel() }

    func save(_ output: ImageTranslationOutput, to url: URL,
              completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard !isSaving else { return }
        let destination: CaptureExport.Destination
        do { destination = try CaptureExport.Destination(url) }
        catch { completion(.failure(error)); return }
        Self.active += 1
        writer = Task {
            let result: Result<Void, Error>
            do {
                try await destination.writeCancellable { handle in
                    let data = try output.pngData()
                    try Task.checkCancellation()
                    try handle.write(contentsOf: data)
                }
                result = .success(())
            } catch {
                result = .failure(error)
            }
            Self.active -= 1
            writer = nil
            completion(result)
        }
    }

    func finishWriting() async { await writer?.value }
}
