import Foundation
import Testing
@testable import Naveway

struct ImageTranslationLayoutTests {
    @Test func projectsVisionCoordinatesIntoAspectFittedImage() {
        let region = ImageTranslationRegion(id: "top", source: "Hello",
            bounds: CGRect(x: 0.125, y: 0.75, width: 0.25, height: 0.125))
        let frame = CGRect(x: 50, y: 100, width: 800, height: 400)
        #expect(region.frame(in: frame) == CGRect(x: 150, y: 150, width: 200, height: 50))
    }

    @Test func mapsTranslatedRegionsByIdentifierAndCopiesInOCRReadingOrder() {
        let regions = [
            ImageTranslationRegion(id: "first", source: "First", bounds: .zero),
            ImageTranslationRegion(id: "second", source: "Second", bounds: .zero),
            ImageTranslationRegion(id: "missing", source: "Missing", bounds: .zero),
        ]
        let result = ImageTranslationResult(regions: regions, responses: [
            (id: "second", text: "Deuxième"), (id: nil, text: "Unknown"),
            (id: "unexpected", text: "Outside the image"), (id: "first", text: "Premier"),
        ])
        #expect(result.translations == ["first": "Premier", "second": "Deuxième"])
        #expect(result.copyText == "Premier\nDeuxième")
    }

    @Test func dictionaryNormalizesTermsWithoutReplacingInteriorUnicode() {
        #expect(DictionaryQuery.term(from: "  café 👩‍💻 \n") == "café 👩‍💻")
        #expect(DictionaryQuery.term(from: "whole\nparagraph") == nil)
        #expect(DictionaryQuery.term(from: String(repeating: "字", count: 161)) == nil)
    }
}
