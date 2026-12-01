import AppKit
import ImageIO
import UniformTypeIdentifiers

enum CaptureFormat: String, CaseIterable, Identifiable {
    case png = "PNG"
    case jpeg = "JPEG"
    var id: Self { self }
    var type: UTType { self == .png ? .png : .jpeg }
}

enum CaptureResolution: String, CaseIterable, Identifiable {
    case original = "Original pixels"
    case points = "1× (image DPI)"
    case half = "Half size"
    var id: Self { self }
}

enum CaptureExport {
    enum Failure: LocalizedError {
        case unreadable, missingDPI, encoding
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The image could not be decoded."
            case .missingDPI: return "This image has no usable resolution metadata. Choose original pixels or half size."
            case .encoding: return "The image could not be exported."
            }
        }
    }

    static func encode(_ data: Data, format: CaptureFormat, resolution: CaptureResolution) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw Failure.unreadable }

        let ratio: Double
        switch resolution {
        case .original: ratio = 1
        case .half: ratio = 0.5
        case .points:
            guard let dpi = props[kCGImagePropertyDPIWidth] as? Double,
                  dpi.isFinite, dpi >= 71 && dpi <= 1200 else { throw Failure.missingDPI }
            ratio = min(1, 72 / dpi)
        }
        if resolution == .original, format == .png,
           CGImageSourceGetType(source) == UTType.png.identifier as CFString { return data }
        let maxSize = max(1, Int((Double(max(width, height)) * ratio).rounded()))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: maxSize]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unreadable
        }
        if format == .jpeg {
            guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.encoding }
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(rect)
            ctx.draw(image, in: rect)
            guard let flattened = ctx.makeImage() else { throw Failure.encoding }
            image = flattened
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, format.type.identifier as CFString, 1, nil)
        else { throw Failure.encoding }
        var metadata: [CFString: Any] = [:]
        if format == .jpeg { metadata[kCGImageDestinationLossyCompressionQuality] = 0.9 }
        if resolution == .points {
            metadata[kCGImagePropertyDPIWidth] = 72
            metadata[kCGImagePropertyDPIHeight] = 72
        }
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        return output as Data
    }
}
