import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BobOCRImageInput {
    static let fileLimit = 8 * 1024 * 1024
    private static let youdaoByteLimit = 749_997
    private static let legacyTencentImageLimit = 3 * 1024 * 1024
    private static let youdaoDimensions = 11...2047
    private static let volcengineDimensions = 256...2048

    let data: Data
    let width: Int
    let height: Int
    private let contentInUpload: CGRect?

    init(_ input: Data, serviceID: String) throws {
        guard !input.isEmpty, input.count <= Self.fileLimit,
              let image = CGImageSourceCreateWithData(input as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else {
            throw BobPluginFailure("Choose a readable image of up to 8 MB for this OCR service.")
        }
        if serviceID == BundledServices.volcengineOCR.id {
            guard width <= 50_000_000 / height, let prepared = try Self.prepareForVolcengine(image) else {
                throw BobPluginFailure("This image could not be prepared within Volcengine OCR’s size limits.")
            }
            self = prepared
            return
        }
        if serviceID == BundledServices.tencentImageOCR.id {
            guard width <= 50_000_000 / height, let prepared = try Self.prepareForLegacyTencent(image) else {
                throw BobPluginFailure("This image could not be prepared for Tencent Cloud Image Translation OCR.")
            }
            self = prepared
            return
        }
        guard serviceID == BundledServices.youdaoOCR.id else {
            self.init(data: input, width: width, height: height)
            return
        }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        let format = CGImageSourceGetType(image) as String?
        let accepted = [UTType.png.identifier, UTType.jpeg.identifier, UTType.bmp.identifier]
        if let format, accepted.contains(format), orientation == 1, input.count <= Self.youdaoByteLimit,
           Self.youdaoDimensions.contains(width), Self.youdaoDimensions.contains(height) {
            self.init(data: input, width: width, height: height)
            return
        }
        guard width <= 50_000_000 / height,
              let resized = try Self.resizeForYoudao(image) else {
            throw BobPluginFailure("This image cannot fit Youdao OCR’s size and aspect-ratio limits.")
        }
        self = resized
    }

    private init(data: Data, width: Int, height: Int, contentInUpload: CGRect? = nil) {
        self.data = data
        self.width = width
        self.height = height
        self.contentInUpload = contentInUpload
    }

    private static func resizeForYoudao(_ source: CGImageSource) throws -> Self? {
        for maximum in [youdaoDimensions.upperBound, 1536, 1024] {
            try Task.checkCancellation()
            guard let thumbnail = thumbnail(source, maximum: maximum),
                  youdaoDimensions.contains(thumbnail.width), youdaoDimensions.contains(thumbnail.height) else { return nil }
            if let data = encode(thumbnail, format: .png, maximumBytes: youdaoByteLimit)
                ?? encode(thumbnail, format: .jpeg, maximumBytes: youdaoByteLimit) {
                return Self(data: data, width: thumbnail.width, height: thumbnail.height)
            }
        }
        return nil
    }

    private static func prepareForVolcengine(_ source: CGImageSource) throws -> Self? {
        try Task.checkCancellation()
        let minimum = volcengineDimensions.lowerBound, maximum = volcengineDimensions.upperBound
        guard let image = thumbnail(source, maximum: maximum) else { return nil }
        let shorterEdge = Double(min(image.width, image.height))
        let longerEdge = Double(max(image.width, image.height))
        let scale = min(Double(maximum) / longerEdge, max(1, Double(minimum) / shorterEdge))
        let contentWidth = Int((Double(image.width) * scale).rounded())
        let contentHeight = Int((Double(image.height) * scale).rounded())
        let width = max(minimum, contentWidth), height = max(minimum, contentHeight)
        let x = (width - contentWidth) / 2, y = (height - contentHeight) / 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: x, y: height - y - contentHeight, width: contentWidth, height: contentHeight))
        guard let upload = context.makeImage() else { return nil }
        let padding = width != contentWidth || height != contentHeight
        // OCR coordinates start at the top-left, while the bitmap drawing context starts at the bottom-left.
        let content = padding ? CGRect(x: x, y: y, width: contentWidth, height: contentHeight) : nil
        for format in [UTType.png, UTType.jpeg] {
            try Task.checkCancellation()
            if let data = encode(upload, format: format, maximumBytes: fileLimit), fitsVolcengineForm(data) {
                return Self(data: data, width: width, height: height, contentInUpload: content)
            }
        }
        return nil
    }

    private static func thumbnail(_ source: CGImageSource, maximum: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maximum]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func prepareForLegacyTencent(_ source: CGImageSource) throws -> Self? {
        for maximum in [4096, 3072, 2048, 1024] {
            try Task.checkCancellation()
            guard let image = thumbnail(source, maximum: maximum) else { return nil }
            if let data = encode(image, format: .png, maximumBytes: legacyTencentImageLimit)
                ?? encode(image, format: .jpeg, maximumBytes: legacyTencentImageLimit) {
                return Self(data: data, width: image.width, height: image.height)
            }
        }
        return nil
    }

    static func imageTranslationData(_ image: CGImage) throws -> Data {
        // Leave space for base64 expansion and the JSON request fields.
        let limit = 6 * 1024 * 1024 - 1024
        let longest = max(image.width, image.height)
        let lengths = [longest] + [3_072, 2_048].filter { $0 < longest }
        for length in lengths {
            try Task.checkCancellation()
            let raster: CGImage
            if length == longest {
                raster = image
            } else {
                let scale = Double(length) / Double(longest)
                let width = max(1, Int((Double(image.width) * scale).rounded()))
                let height = max(1, Int((Double(image.height) * scale).rounded()))
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                guard let resized = context.makeImage() else { continue }
                raster = resized
            }
            if let data = encode(raster, format: .png, maximumBytes: limit)
                ?? encode(raster, format: .jpeg, maximumBytes: limit) {
                try Task.checkCancellation()
                return data
            }
        }
        throw BobPluginFailure("This image could not be prepared within the image translation upload limit.")
    }

    private static func fitsVolcengineForm(_ data: Data) -> Bool {
        let encoded = data.base64EncodedData()
        var bytes = "image_base64=".utf8.count + encoded.count
        for byte in encoded where byte == 0x2b || byte == 0x2f || byte == 0x3d { bytes += 2 }
        return bytes <= fileLimit
    }

    static func encode(_ image: CGImage, format: UTType, maximumBytes: Int = .max) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, format.identifier as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.84,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= maximumBytes else { return nil }
        return output as Data
    }

    func apply(to job: inout BobJob) {
        job.image = data
        job.pixelWidth = width
        job.pixelHeight = height
    }

    func positionsInOriginalImage(_ layout: BobOCRLayout) -> BobOCRLayout {
        guard let contentInUpload else { return layout }
        let uploadWidth = Double(width), uploadHeight = Double(height)

        func bounds(_ box: BobOCRLayout.Bounds?) -> BobOCRLayout.Bounds? {
            guard let box else { return nil }
            let rect = CGRect(x: box.minX * uploadWidth, y: box.minY * uploadHeight,
                              width: (box.maxX - box.minX) * uploadWidth, height: (box.maxY - box.minY) * uploadHeight)
            let visible = rect.intersection(contentInUpload)
            guard !visible.isNull, !visible.isEmpty else { return nil }
            return .init(minX: (visible.minX - contentInUpload.minX) / contentInUpload.width,
                         minY: (visible.minY - contentInUpload.minY) / contentInUpload.height,
                         maxX: (visible.maxX - contentInUpload.minX) / contentInUpload.width,
                         maxY: (visible.maxY - contentInUpload.minY) / contentInUpload.height)
        }

        func line(_ line: BobOCRLayout.Line) -> BobOCRLayout.Line { .init(text: line.text, bounds: bounds(line.bounds)) }
        return .init(lines: layout.lines?.map(line), regions: layout.regions?.map { region in
            let paragraphs = region.paragraphs.map { paragraph in
                BobOCRLayout.Paragraph(lines: paragraph.lines.map(line), bounds: bounds(paragraph.bounds))
            }
            return .init(paragraphs: paragraphs, bounds: bounds(region.bounds))
        })
    }
}
