import Foundation
import Testing
@testable import Naveway

struct BuiltInComparisonTests {
    @Test func deepLAdaptersUseTheExactEndpointAndSerializeExplicitLanguageDirection() throws {
        let request = try DeepLRequest.request(
            for: TranslationContext(text: "你好", provider: .deepLFree, sourceLanguage: .chinese, target: .english),
            key: "fixture-key"
        )
        #expect(request.url?.absoluteString == "https://api-free.deepl.com/v2/translate")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key fixture-key")

        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["text"] as? [String] == ["你好"])
        #expect(json["source_lang"] as? String == "ZH")
        #expect(json["target_lang"] as? String == "EN-US")

        let automatic = try DeepLRequest.request(
            for: TranslationContext(text: "hello", provider: .deepLPro, sourceLanguage: nil, target: .german),
            key: "fixture-key"
        )
        let automaticBody = try #require(automatic.httpBody)
        let automaticJSON = try #require(try JSONSerialization.jsonObject(with: automaticBody) as? [String: Any])
        #expect(automatic.url?.host == "api.deepl.com")
        #expect(automaticJSON["source_lang"] == nil)
        #expect(automaticJSON["target_lang"] as? String == "DE")
    }

    @Test func appleRequiresItsSessionAndNeverUsesADeepLEndpoint() async throws {
        #expect(BuiltInComparisonServices.adapter(for: .apple, apple: nil) == nil)
        #expect(throws: (any Error).self) {
            try DeepLRequest.request(
                for: TranslationContext(text: "hello", provider: .apple, sourceLanguage: nil, target: .french),
                key: "fixture-key"
            )
        }
        let apple = try #require(BuiltInComparisonServices.adapter(for: .apple) { request in
            #expect(request.targetLanguage == "fr")
            return .init(text: "bonjour", detectedSourceLanguage: "en")
        })
        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: nil, targetLanguage: "fr")
        let selection = try TranslationComparisonSelection([apple])
        let results = await TranslationComparison.run(request, using: selection)
        #expect(results.first?.outcome == .translated(.init(text: "bonjour", detectedSourceLanguage: "en")))
    }
}
