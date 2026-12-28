import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import Naveway

struct ImageTranslationLayoutTests {
    @MainActor
    @Test func exportedOverlayMasksTheRegionAndItsRasterEdge() throws {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 160, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 80))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 80, y: 0, width: 10, height: 80))
        let image = try #require(context.makeImage())
        let region = ImageTranslationRegion(id: "line", source: "Hello",
            bounds: CGRect(x: 0.125, y: 0.375, width: 0.75, height: 0.25))
        let result = ImageTranslationResult(regions: [region], responses: [(id: region.id, text: "Hi")])
        let png = try ImageTranslationPreview.pngData(image: image, result: result)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let exported = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let pixels = try MeasurementPixels(exported)

        #expect(exported.width == image.width && exported.height == image.height)
        #expect(pixels.hex(at: CGPoint(x: 85, y: 40)) == "#000000")
        #expect(pixels.hex(at: CGPoint(x: 100, y: 40)) == "#000000")
        #expect(pixels.hex(at: CGPoint(x: 100, y: 28)) == "#000000")
        #expect(pixels.hex(at: CGPoint(x: 100, y: 26)) == "#FFFFFF")
        #expect(pixels.hex(at: CGPoint(x: 85, y: 20)) == "#000000")
        #expect(pixels.hex(at: CGPoint(x: 100, y: 20)) == "#FFFFFF")
    }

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

    @Test func neverInventsAnOverlayForTextWithoutValidCoordinates() {
        let malformed = BobOCRLayout.Bounds(minX: 0, minY: 0, maxX: 0, maxY: 1)
        let layout = BobOCRLayout(lines: nil, regions: [.init(paragraphs: [
            .init(lines: [.init(text: "No position", bounds: nil), .init(text: "Zero-width position", bounds: malformed)], bounds: malformed)
        ], bounds: nil)])
        let recognized = ImageTranslationRecognition(layout: layout)
        #expect(recognized.regions.isEmpty)
        #expect(recognized.hasUnpositionedText)
    }

    @Test func textProviderTranslatesRecognizedRegionsWithoutLosingTheirPositions() async throws {
        let labels = ["Save", "Open", "Save", "Untranslated", "Next Page", "Settings"]
        let regions = labels.enumerated().map { index, text in
            ImageTranslationRegion(id: String(index), source: text,
                bounds: CGRect(x: 0.1, y: Double(index) * 0.12, width: 0.2, height: 0.1))
        }
        let recognition = ImageTranslationRecognition(regions: regions, hasUnpositionedText: true)
        let fixture = ImageTextFixture()
        let service = TranslationComparisonService(identity: .init(id: "fixture", title: "Fixture")) { request in
            try await fixture.translate(request)
        }
        let result = try await ImageTranslationTextService.plugin(service).translate(recognition, source: .english, target: .chinese)

        #expect(result.regions == regions)
        #expect(result.sourceText == labels.joined(separator: "\n"))
        #expect(result.copyText == "保存\n打开\n保存\n下一页\n设置")
        #expect(result.hasMissingTranslations && result.translations["3"] == nil)
        let requests = await fixture.requests
        #expect(requests.count == 5 && Set(requests.map(\.text)) == Set(labels))
        #expect(requests.allSatisfy { $0.sourceLanguage == "en" && $0.targetLanguage == "zh-Hans" })
        #expect(await fixture.maximumActive <= 3)
    }

    @Test func imageRecoveryRequiresTheResourcesForTheFailedStep() {
        for action in [ImageTranslationRecovery.chooseImage, .reloadServices] {
            #expect(action.isAvailable(canTranslate: false, hasResult: false))
        }
        #expect(!ImageTranslationRecovery.chooseImage.offersSettings)
        #expect(ImageTranslationRecovery.reloadServices.offersSettings)
        #expect(!ImageTranslationRecovery.save.offersSettings)
        #expect(!ImageTranslationRecovery.save.isAvailable(canTranslate: true, hasResult: false))
        #expect(ImageTranslationRecovery.save.isAvailable(canTranslate: false, hasResult: true))
        let recognition = ImageTranslationRecognition(regions: [.init(id: "1", source: "A", bounds: .zero)],
                                                      hasUnpositionedText: false)
        for action in [ImageTranslationRecovery.recognize, .hostedImage, .translate(recognition)] {
            #expect(action.offersSettings)
            #expect(!action.isAvailable(canTranslate: false, hasResult: true))
            #expect(action.isAvailable(canTranslate: true, hasResult: false))
        }
    }

    @Test func cancelledImageOperationsDoNotOfferRetriesOrTextFromOtherSteps() {
        for action in [ImageTranslationRecovery.chooseImage, .reloadServices, .hostedImage, .recognize, .save] {
            #expect(ImageTranslationFailure(CancellationError(), recovery: action) == nil)
            #expect(action.recognizedText == nil)
        }
        let layout = ImageTranslationRecognition(regions: [], hasUnpositionedText: true)
        #expect(ImageTranslationFailure(CancellationError(), recovery: .translate(layout)) == nil)
        #expect(ImageTranslationRecovery.translate(layout).recognizedText == nil)
    }

    @Test func failedImageTextTranslationCanReusePositionsAndReadingOrder() async throws {
        let regions = ["Open", "Save", "Open"].enumerated().map { index, text in
            ImageTranslationRegion(id: String(index), source: text,
                bounds: CGRect(x: 0.15, y: 0.8 - Double(index) * 0.25, width: 0.5, height: 0.1))
        }
        let layout = ImageTranslationRecognition(regions: regions, hasUnpositionedText: true)
        let adapter = TranslationComparisonService(identity: .init(id: "offline", title: "Offline")) { _ in
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await ImageTranslationTextService.plugin(adapter).translate(layout, source: .english, target: .chinese)
            Issue.record("Expected a translation failure.")
        } catch {
            let issue = try #require(ImageTranslationFailure(error, recovery: .translate(layout)))
            #expect(issue.recovery.recognizedText == "Open\nSave\nOpen")
            guard case .translate(let saved) = issue.recovery else {
                Issue.record("Expected a text-only retry.")
                return
            }
            let fixture = ImageTextFixture()
            let retry = TranslationComparisonService(identity: adapter.identity) { request in
                try await fixture.translate(request)
            }
            let result = try await ImageTranslationTextService.plugin(retry).translate(saved, source: .english, target: .chinese)
            #expect(saved.hasUnpositionedText)
            #expect(result.regions == regions)
            #expect(result.copyText == "打开\n保存\n打开")
            #expect(await fixture.requests.count == 2)
        }
    }

    @Test func cancellingAnOverlayStopsDispatchingRemainingRegions() async throws {
        let regions = (0..<12).map { id in ImageTranslationRegion(id: String(id), source: "Row \(id)", bounds: .zero) }
        let recognition = ImageTranslationRecognition(regions: regions, hasUnpositionedText: false)
        let fixture = ImageTextFixture()
        let adapter = TranslationComparisonService(identity: .init(id: "fixture", title: "Fixture")) { request in
            try await fixture.translate(request, delay: .seconds(10))
        }
        let job = Task { try await ImageTranslationTextService.plugin(adapter).translate(recognition, source: .english, target: .french) }
        for _ in 0..<150 {
            if await !fixture.requests.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        let requests = await fixture.requests
        #expect(!requests.isEmpty && requests.count <= 3)
        #expect(await fixture.active == 0)
    }

    @Test func dictionaryRetriesOnlyMissesAndStopsAfterOneRetry() async {
        var calls: [String] = []
        let direct = await DictionaryQuery.resolve("first") { calls.append($0); return "definition" }
        let transient = await DictionaryQuery.resolve("second") { term in
            calls.append(term)
            return calls.count == 2 ? nil : "recovered"
        }
        let unknown = await DictionaryQuery.resolve("third") { calls.append($0); return nil }
        #expect(direct == "definition" && transient == "recovered" && unknown == nil)
        #expect(calls == ["first", "second", "second", "third", "third"])
    }

    @Test func dictionaryCancellationDuringFirstMissPreventsRetry() async {
        let result = await Task {
            var reads = 0
            let definition = await DictionaryQuery.resolve("cancel") { _ in
                reads += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return nil
            }
            return (definition, reads)
        }.value
        #expect(result.0 == nil && result.1 == 1)
    }

    @Test func dictionaryNormalizesTermsWithoutReplacingInteriorUnicode() {
        #expect(DictionaryQuery.term(from: "  café 👩‍💻 \n") == "café 👩‍💻")
        #expect(DictionaryQuery.term(from: "whole\nparagraph") == nil)
        #expect(DictionaryQuery.term(from: String(repeating: "字", count: 161)) == nil)
    }

    @Test func dictionarySelectionPreservesUnicodeAndRejectsInvalidRanges() throws {
        guard #available(macOS 15.0, *) else { return }
        let input = "A multiline introduction\n你好，cafe\u{301} 👩‍💻!\n" + String(repeating: "字", count: 180)
        let target = "cafe\u{301} 👩‍💻"
        let range = try #require(input.range(of: target))
        let selected = TextSelection(range: range)
        #expect(DictionaryQuery.term(from: input) == nil)
        let text = try #require(DictionaryQuery.selectedText(in: input, selection: selected))
        #expect(text.utf8.elementsEqual(target.utf8))
        #expect(DictionaryQuery.selectedText(in: input, selection: TextSelection(insertionPoint: range.lowerBound)) == nil)
        #expect(DictionaryQuery.selectedText(in: "new", selection: selected) == nil)
        #expect(DictionaryQuery.selectedText(in: input, selection: nil) == nil)
    }

    @Test func editingTheWordClearsTheDefinitionAndRejectsANewerCompletionForTheOldWord() throws {
        let lookup = DictionaryLookup()
        lookup.input = "  hello "
        lookup.submit()
        let original = try #require(lookup.request)
        lookup.complete("greeting", for: original)
        lookup.input = "hello"
        #expect(lookup.result == "greeting")
        lookup.input = "another"
        #expect(lookup.result == nil && lookup.request == nil && !lookup.finished)
        lookup.complete("obsolete", for: original)
        #expect(lookup.result == nil)
        lookup.input = "hello"
        lookup.submit()
        let retry = try #require(lookup.request)
        #expect(retry != original)
        lookup.complete("obsolete", for: original)
        #expect(lookup.result == nil && !lookup.finished)
        lookup.complete(nil, for: retry)
        #expect(lookup.result == nil && lookup.finished)
    }

    @Test func invalidDictionaryInputDoesNotKeepAStaleCopyAction() throws {
        let lookup = DictionaryLookup()
        lookup.input = String(repeating: "字", count: 160)
        lookup.submit()
        lookup.complete("fixture", for: try #require(lookup.request))
        for invalid in [lookup.input + "字", "\n", "one\ntwo"] {
            lookup.input = invalid
            lookup.submit()
            #expect(!lookup.finished && lookup.result == nil && lookup.request == nil)
        }
    }
    @Test func dictionaryBackAndForwardKeepOnlySubmittedTermsAndRejectOutOfOrderReplies() throws {
        let lookup = DictionaryLookup()
        lookup.input = "  hello "
        lookup.submit()
        let first = try #require(lookup.request)
        lookup.input = "你好"
        lookup.submit()
        let second = try #require(lookup.request)
        lookup.complete("   \n", for: second)
        #expect(lookup.finished && lookup.result == nil && lookup.canGoBack)
        lookup.back()
        let revisited = try #require(lookup.request)
        #expect(revisited.term == "hello" && revisited != first && !lookup.canGoBack && lookup.canGoForward)
        lookup.complete("outdated", for: first)
        #expect(!lookup.finished && lookup.result == nil)
        lookup.complete("greeting", for: revisited)
        lookup.forward()
        #expect(lookup.request?.term == "你好" && !lookup.finished && lookup.result == nil)
        lookup.clear()
        lookup.complete("obsolete", for: second)
        #expect(!lookup.canClear && !lookup.canGoBack && !lookup.canGoForward)
        #expect(lookup.input.isEmpty && lookup.request == nil && lookup.result == nil)
    }

    @Test func dictionaryEditsCanReturnToTheLastTermAndNewLookupsDiscardOnlyForwardHistory() {
        let lookup = DictionaryLookup()
        for word in ["one", "two", "two"] {
            lookup.input = word
            lookup.submit()
        }
        lookup.input = "bad\nterm"
        lookup.submit()
        #expect(lookup.request == nil && lookup.canGoBack)
        lookup.back()
        #expect(lookup.request?.term == "two")
        lookup.back()
        #expect(lookup.request?.term == "one" && lookup.canGoForward)
        lookup.input = "three"
        lookup.submit()
        lookup.forward()
        #expect(lookup.request?.term == "three" && !lookup.canGoForward)
        lookup.back()
        #expect(lookup.request?.term == "one" && !lookup.canGoBack)
    }

    @Test func dictionaryTrailIsBoundedAndIsolatedBetweenWindows() {
        let lookup = DictionaryLookup()
        for i in 0..<40 {
            lookup.input = "word \(i)"
            lookup.submit()
        }
        for _ in 0..<40 { lookup.back() }
        #expect(!lookup.canGoBack && lookup.input == "word 8" && lookup.canGoForward)
        let other = DictionaryLookup()
        #expect(!other.canGoForward && !other.canGoBack && !other.canClear)
    }
}

private actor ImageTextFixture {
    private(set) var requests: [TranslationComparisonRequest] = []
    private(set) var active = 0
    private(set) var maximumActive = 0

    func translate(_ request: TranslationComparisonRequest, delay: Duration? = nil) async throws -> TranslationComparisonPayload {
        requests.append(request)
        active += 1
        maximumActive = max(active, maximumActive)
        defer { active -= 1 }
        try await Task.sleep(for: delay ?? (request.text == "Save" ? .milliseconds(45) : .milliseconds(5)))
        switch request.text {
        case "Save": return .init(text: "**保存**", format: .markdown)
        case "Open": return .init(text: "打开")
        case "Next Page": return .init(text: "下一页")
        case "Settings": return .init(text: "设置")
        default: return .init(text: "  ")
        }
    }
}
