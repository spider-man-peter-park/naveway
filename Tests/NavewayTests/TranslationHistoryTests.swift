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
}
