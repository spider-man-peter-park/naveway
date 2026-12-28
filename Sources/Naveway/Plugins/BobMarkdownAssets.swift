import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BobMarkdownSource: Codable, Hashable, Sendable {
    let identifier: String
    let version: String
    let installationID: UUID?

    init(_ service: BobService) {
        identifier = service.id
        version = service.package.info.version
        installationID = service.installationID
    }
}

struct BobMarkdownAssets: Sendable {
    let source: BobMarkdownSource
    let packageFiles: [String: Data]
    let privateFiles: [String: Data]

    struct Image {
        let data: Data
        let mediaType: String
    }

    func image(at url: URL) -> Image? {
        guard let address = URLComponents(url: url, resolvingAgainstBaseURL: false),
              address.scheme?.lowercased() == "bob-plugin", address.percentEncodedHost == source.identifier,
              address.user == nil, address.password == nil, address.port == nil,
              address.query == nil, address.fragment == nil,
              let path = address.percentEncodedPath.removingPercentEncoding, path.hasPrefix("/") else { return nil }

        let key = String(path.dropFirst())
        guard BobPrivateFiles.valid(key) else { return nil }
        let data = key.hasPrefix("$sandbox/") ? privateFiles[String(key.dropFirst("$sandbox/".count))] : packageFiles[key]
        guard let data, let mediaType = Self.imageType(data) else { return nil }
        return Image(data: data, mediaType: mediaType)
    }

    private static func imageType(_ data: Data) -> String? {
        let metadata = [kCGImageSourceShouldCache: false] as CFDictionary
        let imageTypes: [UTType] = [.png, .jpeg, .gif, .webP]
        guard let image = CGImageSourceCreateWithData(data as CFData, metadata),
              CGImageSourceGetStatus(image) == .statusComplete,
              let identifier = CGImageSourceGetType(image) as String?,
              let mediaType = imageTypes.first(where: { $0.identifier == identifier })?.preferredMIMEType else { return nil }

        // Bound the decoded pixels across all frames before handing the asset to WebKit.
        let frames = CGImageSourceGetCount(image)
        guard frames > 0, frames <= 256 else { return nil }
        var remainingPixels = 32_000_000
        for frame in 0..<frames {
            guard let details = CGImageSourceCopyPropertiesAtIndex(image, frame, metadata) as? [CFString: Any],
                  let width = details[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = details[kCGImagePropertyPixelHeight] as? Int, height > 0,
                  width <= remainingPixels / height else { return nil }
            remainingPixels -= width * height
        }
        return mediaType
    }
}
