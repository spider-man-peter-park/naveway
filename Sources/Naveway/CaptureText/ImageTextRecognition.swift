import Foundation
import ImageIO
import Vision

enum ImageTextRecognition {
    static func recognize(_ data: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw RecognitionError.unreadableImage }

            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
                .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            let handler = VNImageRequestHandler(cgImage: image, orientation: orientation)
            let barcodes = VNDetectBarcodesRequest()
            barcodes.symbologies = [.qr]
            try handler.perform([request, barcodes])

            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            var seen = Set(lines)
            let codes = (barcodes.results ?? []).compactMap(\.payloadStringValue)
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            let text = (lines + codes).joined(separator: "\n")
            guard !text.isEmpty else { throw RecognitionError.emptyImage }
            return text
        }.value
    }

    private enum RecognitionError: LocalizedError {
        case unreadableImage, emptyImage

        var errorDescription: String? {
            switch self {
            case .unreadableImage: "This image could not be read. Choose another image."
            case .emptyImage: "No text or QR content was found. Try a clearer image."
            }
        }
    }
}
