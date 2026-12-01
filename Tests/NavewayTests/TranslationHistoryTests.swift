import Foundation
import Testing
@testable import Naveway

struct TranslationHistoryTests {
    @Test func preservesFavoritesAndDeduplicatesIdenticalProviderResults() throws {
        var history = TranslationHistory()
        history.record(source: "bonjour", result: "hello", provider: "Apple", language: "en")
        let favorite = try #require(history.entries.first)
        history.toggleFavorite(favorite.id)
        for index in 0..<55 {
            history.record(source: "\(index)", result: "text", provider: "Apple", language: "en")
        }
        history.record(source: "bonjour", result: "hello", provider: "Apple", language: "en")
        #expect(history.entries.count == 51)
        #expect(history.entries.first?.id == favorite.id)
        #expect(history.entries.first?.favorite == true)
    }

    @Test func historicalAppleFrenchResultKeepsItsProvenanceUnderDeepLGermanSelection() throws {
        let saved = SavedTranslation(id: UUID(), source: "hello", result: "bonjour", provider: "Apple",
                                     language: "fr", sourceLanguage: "en", favorite: true)
        let apple = TranslationContext(text: "hello", provider: .apple, sourceLanguage: .english, target: .french)
        let deepL = TranslationContext(text: "new source", provider: .deepLPro, sourceLanguage: nil, target: .german)

        #expect(TranslationPresentation.current(saved, apple).visible(for: deepL) == nil)

        let preview = try #require(TranslationPresentation.history(saved).visible(for: deepL))
        #expect(preview.historical)
        #expect(preview.entry.result == "bonjour")
        #expect(preview.entry.provider == "Apple")
        #expect(preview.entry.language == "fr")
        #expect(preview.entry.sourceLanguage == "en")
    }

    @Test func historyCapacityPreservesFavoritesAndExportsHistoryAndFavoritesSeparately() throws {
        var history = TranslationHistory()
        history.record(source: "hello", result: "bonjour", provider: "Apple",
                       language: "fr", sourceLanguage: "en", recentLimit: 1)
        let favorite = try #require(history.entries.first)
        history.toggleFavorite(favorite.id, recentLimit: 1)
        history.record(source: "draft", result: "Brouillon", provider: "Apple", language: "fr", recentLimit: 1)
        history.record(source: "new\nmultiline", result: "Neu", provider: "DeepL Pro", language: "de", recentLimit: 1)

        #expect(history.entries.count == 2)
        let complete = history.exportMarkdown(.history)
        let favorites = history.exportMarkdown(.favorites)
        #expect(complete.contains("> new\n> multiline"))
        #expect(complete.contains("> bonjour"))
        #expect(!complete.contains("Brouillon"))
        #expect(favorites.contains("Apple · en → fr"))
        #expect(!favorites.contains("DeepL Pro"))

        history.trimRecent(to: 0)
        #expect(history.entries.map(\.id) == [favorite.id])
    }

    @Test func loadsStoredHistoryThatPredatesSourceLanguage() throws {
        let old = Data("""
            {"entries":[{"id":"31DDE560-3ADC-45A8-A5E5-C239FC5FFA90","source":"hello",
                         "result":"bonjour","provider":"Apple","language":"fr","favorite":true}]}
            """.utf8)
        let decoded = try JSONDecoder().decode(TranslationHistory.self, from: old)
        let item = try #require(decoded.entries.first)
        #expect(item.sourceLanguage == nil)
        #expect(item.favorite)
    }
    @Test func historyPreservesMarkdownFormatAndTheUnrenderedCopyText() throws {
        let raw = "## Title\n\n**bold**\n"
        var history = TranslationHistory()
        history.record(source: "source", result: raw, provider: "Plugin", language: "en", format: .markdown)
        let serialized = try JSONEncoder().encode(history)
        let saved = try #require(JSONDecoder().decode(TranslationHistory.self, from: serialized).entries.first)
        #expect(saved.format == .markdown)
        #expect(saved.result == raw)
        #expect(TranslationMarkdownPreview.lines(in: saved.result) == [
            .heading(2, "Title"), .blank, .text("**bold**"), .blank
        ])
        let alternative = TranslationMarkdownPreview.inline("![preview only](https://example.org/photo.png)")
        #expect(String(alternative.characters).contains("preview only"))
        #expect(!String(alternative.characters).contains("https://"))
    }
}
