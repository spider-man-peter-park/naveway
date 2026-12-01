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
            try handler.perform([request])

            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
            guard !text.isEmpty else { throw RecognitionError.emptyImage }
            return text
        }.value
    }

    private enum RecognitionError: LocalizedError {
        case unreadableImage, emptyImage

        var errorDescription: String? {
            switch self {
            case .unreadableImage: "This image could not be read. Choose another image."
            case .emptyImage: "No text was found. Try an image with clearer text."
            }
        }
    }
}
