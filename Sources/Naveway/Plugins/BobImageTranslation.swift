import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BobHostedImageTranslation: Sendable {
    private let raster: ImageTranslationRaster
    var image: CGImage { raster.preview }
    var exportImage: CGImage { raster.output }
    var reduced: Bool { raster.reduced }
    let sourceText: String
    let text: String

    init(_ payload: BobImageTranslationPayload) throws {
        let metadata = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(payload.image as CFData, metadata),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let format = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier].contains(format),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, metadata) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= ImageTranslationRaster.maximumPixels / height,
              let raster = ImageTranslationRaster(from: source) else {
            throw BobPluginFailure("The translated image could not be read.")
        }
        self.raster = raster
        sourceText = payload.sourceText
        text = payload.text
    }

    func pngData() throws -> Data {
        try Task.checkCancellation()
        guard let data = BobOCRImageInput.encode(exportImage, format: .png) else {
            throw BobPluginFailure("The translated image could not be rendered.")
        }
        return data
    }
}

extension BobWorkflowServices {
    static func imageTranslationJob(_ image: CGImage, with service: BobService, target: String,
                                    store: BobPluginStore) async throws -> BobJob {
        guard service.package.imageTranslationTargets?.contains(target) == true else {
            throw BobPluginFailure("Choose a target language supported by the image translation service.")
        }
        var job = try await store.runnable(id: service.id, kind: .imageTranslate, version: service.package.info.version)
        guard job.service.installationID == service.installationID else {
            throw BobPluginFailure("The selected plugin changed. Reload the available services.")
        }
        job.image = try BobOCRImageInput.imageTranslationData(image)
        job.to = target
        return job
    }

    static func translateImage(_ image: CGImage, with service: BobService, target: String,
                               store: BobPluginStore = .shared, executable: URL? = Bundle.main.executableURL) async throws -> BobHostedImageTranslation {
        let job = try await imageTranslationJob(image, with: service, target: target, store: store)
        let result = try await BobPluginRunner.invoke(job, executable: executable)
        try Task.checkCancellation()
        guard let payload = result.imageTranslation else {
            throw BobPluginFailure("The image translation service returned an invalid result.")
        }
        return try BobHostedImageTranslation(payload)
    }
}
