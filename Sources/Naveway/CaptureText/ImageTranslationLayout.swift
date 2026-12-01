import Foundation

struct ImageTranslationRegion: Identifiable, Equatable, Sendable {
    let id: String
    let source: String
    let bounds: CGRect

    func frame(in imageFrame: CGRect) -> CGRect {
        let box = bounds.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isNull, !box.isEmpty else { return .zero }
        return CGRect(x: imageFrame.minX + box.minX * imageFrame.width,
                      y: imageFrame.minY + (1 - box.maxY) * imageFrame.height,
                      width: box.width * imageFrame.width, height: box.height * imageFrame.height)
    }
}

struct ImageTranslationResult {
    let regions: [ImageTranslationRegion]
    let translations: [String: String]

    var copyText: String {
        regions.compactMap { translations[$0.id] }.joined(separator: "\n")
    }

    init(regions: [ImageTranslationRegion], responses: [(id: String?, text: String)]) {
        self.regions = regions
        let identifiers = Set(regions.map(\.id))
        var translated: [String: String] = [:]
        for response in responses {
            guard let key = response.id, identifiers.contains(key), !response.text.isEmpty else { continue }
            translated[key] = response.text
        }
        translations = translated
    }
}
