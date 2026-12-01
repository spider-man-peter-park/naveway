import Foundation
import ImageIO
import Vision

enum ImageTextRecognition {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case textAndQR = "Text and QR"
        case textOnly = "Text Only"
        case qrOnly = "QR Only"

        var id: Self { self }
    }

    struct Batch: Sendable {
        var texts: [String] = []
        var failures: [Failure] = []

        struct Failure: Sendable {
            let name: String
            let message: String
        }

        var text: String { texts.joined(separator: "\n\n") }

        var failureSummary: String? {
            guard let first = failures.first else { return nil }
            if failures.count == 1 { return "\(first.name): \(first.message)" }
            let otherCount = failures.count - 1
            return "\(first.name): \(first.message) \(otherCount) more failed."
        }
    }

    static func recognize(_ data: Data, mode: Mode = .textAndQR) async throws -> String {
        let work = Task.detached(priority: .userInitiated) { try recognizeImage(data, mode: mode) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    static func recognizeFiles(_ files: [URL], mode: Mode) async throws -> Batch {
        let work = Task.detached(priority: .userInitiated) {
            var batch = Batch()
            for file in files {
                try Task.checkCancellation()
                do {
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)
                    batch.texts.append(try recognizeImage(data, mode: mode))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    batch.failures.append(.init(name: file.lastPathComponent, message: error.localizedDescription))
                }
            }
            return batch
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func recognizeImage(_ data: Data, mode: Mode) throws -> String {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw RecognitionError.unreadableImage }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

        return try recognizePixels(image, orientation: orientation, mode: mode)
    }

    static func recognizePixels(_ image: CGImage, orientation: CGImagePropertyOrientation = .up, mode: Mode) throws -> String {
        try Task.checkCancellation()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.automaticallyDetectsLanguage = true
        text.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let barcodes = VNDetectBarcodesRequest()
        barcodes.symbologies = [.qr]
        let requests: [VNRequest]
        switch mode {
        case .textAndQR: requests = [text, barcodes]
        case .textOnly: requests = [text]
        case .qrOnly: requests = [barcodes]
        }
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation)
        try handler.perform(requests)
        try Task.checkCancellation()

        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        var seen = Set(lines)
        let codes = (barcodes.results ?? []).compactMap(\.payloadStringValue)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let recognized = (lines + codes).joined(separator: "\n")
        guard !recognized.isEmpty else { throw RecognitionError.emptyImage(mode) }
        return recognized
    }

    private enum RecognitionError: LocalizedError {
        case unreadableImage
        case emptyImage(Mode)

        var errorDescription: String? {
            switch self {
            case .unreadableImage: "This image could not be read. Choose another image."
            case .emptyImage(.textAndQR): "No text or QR content was found. Try a clearer image."
            case .emptyImage(.textOnly): "No text was found. Try a clearer image."
            case .emptyImage(.qrOnly): "No QR code was found. Try a clearer image."
            }
        }
    }
}
