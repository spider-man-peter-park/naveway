import CoreImage
import CoreML
import Foundation
import ImageIO
import Vision

enum ImageTextRecognition {
    private static let languages = ["zh-Hans", "zh-Hant", "en-US"]

    static func recognize(_ data: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw RecognitionError.unreadableImage }

            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
                .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

            let request = makeRequest(revision: VNRecognizeTextRequest.defaultRevision)
            let observations: [VNRecognizedTextObservation]
            do {
                observations = try perform(request, on: image, orientation: orientation, options: [:])
            } catch {
                observations = try retryOnCPU(image, orientation: orientation,
                                              revision: request.revision, firstError: error)
            }
            let text = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            guard !text.isEmpty else { throw RecognitionError.emptyImage }
            return text
        }.value
    }

    private static func makeRequest(revision: Int) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.revision = revision
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.automaticallyDetectsLanguage = request.revision >= VNRecognizeTextRequestRevision3
        return request
    }

    private static func perform(_ request: VNRecognizeTextRequest, on image: CGImage,
                                orientation: CGImagePropertyOrientation,
                                options: [VNImageOption: Any]) throws -> [VNRecognizedTextObservation] {
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: options)
        try handler.perform([request])
        return request.results ?? []
    }

    static func retryOnCPU(_ image: CGImage, orientation: CGImagePropertyOrientation,
                           revision: Int, firstError: Error) throws -> [VNRecognizedTextObservation] {
        let software = CIContext(options: [.useSoftwareRenderer: true])
        var failures = ["Automatic (revision \(revision)): \(diagnostic(firstError))"]
        // Older accurate revisions can run on hosts without the current model's accelerator.
        let revisions = VNRecognizeTextRequest.supportedRevisions.filter { $0 <= revision }.reversed()
        for candidate in revisions {
            let request = makeRequest(revision: candidate)
            do {
                guard try Set(languages).isSubset(of: request.supportedRecognitionLanguages()) else { continue }
                let devices = try request.supportedComputeStageDevices
                guard !devices.isEmpty, devices.values.allSatisfy({ $0.contains(where: isCPU) }) else {
                    failures.append("CPU (revision \(candidate)): Vision reports no CPU for all request stages.")
                    continue
                }
                for (stage, supported) in devices {
                    request.setComputeDevice(supported.first(where: isCPU), for: stage)
                }
                return try perform(request, on: image, orientation: orientation, options: [.ciContext: software])
            } catch {
                failures.append("CPU (revision \(candidate)): \(diagnostic(error))")
            }
        }
        throw RecognitionError.engineFailure(failures)
    }

    private static func isCPU(_ device: MLComputeDevice) -> Bool {
        if case .cpu = device { return true }
        return false
    }

    private static func diagnostic(_ error: Error) -> String {
        var details: [String] = []
        var next: NSError? = error as NSError
        while let current = next, details.count < 5 {
            details.append("\(current.domain) (\(current.code)): \(current.localizedDescription)")
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return details.joined(separator: " → ")
    }

    private enum RecognitionError: LocalizedError {
        case unreadableImage, emptyImage, engineFailure([String])

        var errorDescription: String? {
            switch self {
            case .unreadableImage: "This image could not be read. Choose another image."
            case .emptyImage: "No text was found. Try an image with clearer text."
            case .engineFailure(let failures): "Vision could not run text recognition.\n" + failures.joined(separator: "\n")
            }
        }
    }
}
