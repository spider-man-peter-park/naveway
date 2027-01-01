import CoreGraphics
import Foundation

struct ImageTranslationRegion: Identifiable, Equatable, Sendable {
    let id: String
    let source: String
    let bounds: CGRect
    var estimatedLineHeight = false

    func frame(in imageFrame: CGRect) -> CGRect {
        let box = bounds.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isNull, !box.isEmpty else { return .zero }
        return CGRect(x: imageFrame.minX + box.minX * imageFrame.width,
                      y: imageFrame.minY + (1 - box.maxY) * imageFrame.height,
                      width: box.width * imageFrame.width, height: box.height * imageFrame.height)
    }
}

struct ImageTranslationRecognition: Sendable {
    let regions: [ImageTranslationRegion]
    let hasUnpositionedText: Bool
}

extension ImageTranslationRecognition {
    init(positioned: ImageTextRecognition.PositionedText, transcript: String?) throws {
        guard let lines = positioned.physicalLines() else { throw ImageTranslationError.noText }
        regions = lines.enumerated().map { index, line in
            ImageTranslationRegion(id: String(index), source: line.text, bounds: line.bounds, estimatedLineHeight: true)
        }
        // A transcript may include words outside the accessibility overlay. Only
        // place the recovered rows, and let accurate Vision finish in that case.
        hasUnpositionedText = !ImageTextRecognition.coversTranscript(transcript, with: lines.map(\.text).joined())
    }

    init(layout: BobOCRLayout) {
        let placements = layout.lines.map { $0.compactMap(Placement.init(line:)) }
            ?? (layout.regions ?? []).flatMap(Self.placements)
        regions = placements.enumerated().compactMap { index, placement in
            placement.bounds.map { ImageTranslationRegion(id: String(index), source: placement.text, bounds: $0) }
        }
        hasUnpositionedText = regions.count < placements.count
    }

    private struct Placement {
        let text: String
        let bounds: CGRect?

        init(text: String, bounds: CGRect?) {
            self.text = text
            self.bounds = bounds
        }

        init?(line: BobOCRLayout.Line) {
            guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.init(text: line.text, bounds: line.bounds?.visionRect)
        }
    }

    private static func placements(_ region: BobOCRLayout.Region) -> [Placement] {
        let paragraphs = region.paragraphs.compactMap { paragraph -> (lines: [Placement], box: CGRect?)? in
            let lines = paragraph.lines.compactMap(Placement.init(line:))
            guard !lines.isEmpty else { return nil }
            let boxes = lines.compactMap(\.bounds)
            let enclosed = boxes.count == lines.count ? boxes.reduce(CGRect.null) { $0.union($1) } : nil
            return (lines, paragraph.bounds?.visionRect ?? enclosed)
        }
        if paragraphs.contains(where: { $0.box == nil }), let box = region.bounds?.visionRect {
            let text = paragraphs.map { $0.lines.map(\.text).joined(separator: "\n") }.joined(separator: "\n\n")
            return [.init(text: text, bounds: box)]
        }
        return paragraphs.flatMap { paragraph in
            guard let box = paragraph.box else { return paragraph.lines }
            return [.init(text: paragraph.lines.map(\.text).joined(separator: "\n"), bounds: box)]
        }
    }
}

extension BobOCRLayout.Bounds {
    var visionRect: CGRect? {
        guard [minX, minY, maxX, maxY].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              minX < maxX, minY < maxY else { return nil }
        return CGRect(x: minX, y: 1 - maxY, width: maxX - minX, height: maxY - minY)
    }
}

struct ImageTranslationResult: Sendable {
    let regions: [ImageTranslationRegion]
    let translations: [String: String]

    var copyText: String {
        regions.compactMap { translations[$0.id] }.joined(separator: "\n")
    }

    var sourceText: String { regions.map(\.source).joined(separator: "\n") }
    var hasMissingTranslations: Bool { translations.count < regions.count }

    init(regions: [ImageTranslationRegion], responses: [(id: String?, text: String)]) {
        self.regions = regions
        let identifiers = Set(regions.map(\.id))
        var translated: [String: String] = [:]
        for response in responses {
            guard let key = response.id, identifiers.contains(key),
                  !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            translated[key] = response.text
        }
        translations = translated
    }
}
