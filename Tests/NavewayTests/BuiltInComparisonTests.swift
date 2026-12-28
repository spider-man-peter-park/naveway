import Foundation
import Testing
@testable import Naveway

struct BuiltInComparisonTests {
    @Test func aDeepLDraftCannotMoveToAnotherPlanOrReappearAfterSelectingAPlugin() {
        var draft = DeepLKeyDraft()
        draft.edit("fixture-free", for: .deepLFree)
        draft.select(.deepLFree, externalID: nil)
        #expect(draft.hasChanges && draft.text(for: .deepLFree) == "fixture-free")
        #expect(draft.text(for: .deepLPro).isEmpty)
        draft.select(.deepLFree, externalID: "external")
        draft.select(.deepLFree, externalID: nil)
        #expect(!draft.hasChanges && draft.text(for: .deepLFree).isEmpty)
        draft.edit("fixture-pro", for: .deepLPro)
        draft.select(.deepLFree, externalID: nil)
        #expect(!draft.hasChanges)
        draft.edit("fixture-free", for: .deepLFree)
        draft.select(.apple, externalID: nil)
        #expect(!draft.hasChanges)
    }

    @Test func savingADeepLDraftOnlyWritesTheChosenPlanAndThenClearsTheField() throws {
        var draft = DeepLKeyDraft()
        var store: [TranslationProvider: String] = [.deepLFree: "keep"]
        draft.edit("\n fixture-pro \t", for: .deepLPro)
        #expect(throws: (any Error).self) {
            try draft.save(for: .deepLFree) { value, plan in store[plan] = value }
        }
        try draft.save(for: .deepLPro) { value, plan in store[plan] = value }
        #expect(!draft.hasChanges && draft.text(for: .deepLPro).isEmpty)
        #expect(store == [.deepLFree: "keep", .deepLPro: "fixture-pro"])
        draft.edit("discard", for: .deepLFree)
        draft.edit("", for: .deepLFree)
        #expect(!draft.hasChanges && store[.deepLFree] == "keep")
    }

    @Test func keySaveFailurePreservesOnlyItsOwnEditableDraft() {
        var draft = DeepLKeyDraft()
        draft.edit("fixture", for: .deepLFree)
        #expect(throws: (any Error).self) {
            try draft.save(for: .deepLFree) { _, _ in throw TranslationProviderError.credential(-1) }
        }
        #expect(draft.hasChanges && draft.text(for: .deepLFree) == "fixture")
        draft.select(.deepLPro, externalID: nil)
        #expect(!draft.hasChanges)
    }

    @Test func invalidDeepLKeyIsRejectedBeforeSavingOrPreparingARequest() throws {
        let context = TranslationContext(text: "fixture", provider: .deepLFree, sourceLanguage: nil, target: .english)
        for invalid in ["", " \r\n", "two keys", "a\nb", "a\tb", "a\u{0000}b", "a\u{200B}b"] {
            var draft = DeepLKeyDraft()
            draft.edit(invalid, for: .deepLFree)
            #expect(throws: (any Error).self) {
                try draft.save(for: .deepLFree) { _, _ in Issue.record("Invalid input reached storage") }
            }
            #expect(throws: (any Error).self) { try DeepLRequest.request(for: context, key: invalid) }
        }
        let request = try DeepLRequest.request(for: context, key: "\nfixture-key ")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key fixture-key")
    }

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
        #expect(automaticJSON["model_type"] == nil)
        #expect(automaticJSON["target_lang"] as? String == "DE")
    }

    @Test func deepLModelPreferenceIsPerPlanAndAnExplicitRequestKeepsItsValue() throws {
        let suite = "DeepLModel-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(DeepLModel.latency.rawValue, forKey: DeepLModel.freeKey)
        defaults.set(DeepLModel.preferQuality.rawValue, forKey: DeepLModel.proKey)
        #expect(DeepLModel.selected(for: .deepLFree, defaults: defaults) == .latency)
        #expect(DeepLModel.selected(for: .deepLPro, defaults: defaults) == .preferQuality)
        #expect(DeepLModel.selected(for: .apple, defaults: defaults) == .serviceDefault)

        let context = TranslationContext(text: "hello", provider: .deepLPro, sourceLanguage: .english, target: .french,
                                         deepLModel: .quality)
        let request = try DeepLRequest.request(for: context, key: "fixture-key", model: .preferQuality)
        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model_type"] as? String == "quality_optimized")
        #expect(json["source_lang"] as? String == "EN")
        #expect(request.url?.host == "api.deepl.com")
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

    @Test func deepLImageBatchesPreserveOrderWithinRequestLimitsAndRejectMissingResponses() throws {
        let context = TranslationContext(text: "", provider: .deepLPro, sourceLanguage: .chinese, target: .french)
        let texts = [String(repeating: "界", count: 24_000), String(repeating: "字", count: 24_000)]
            + (0..<51).map { "Label \($0)" }
        let batches = try DeepLRequest.batchRequests(texts, for: context, key: "fixture-key", model: .quality)
        #expect(batches.count >= 3 && batches.allSatisfy { (1...50).contains($0.count) })
        var payload: [String] = []
        for (request, count) in batches {
            let body = try #require(request.httpBody)
            #expect(body.count <= 128 * 1024)
            #expect(request.url?.host == "api.deepl.com")
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["model_type"] as? String == "quality_optimized" && json["target_lang"] as? String == "FR")
            let chunk = try #require(json["text"] as? [String])
            #expect(chunk.count == count)
            payload += chunk
        }
        #expect(payload == texts)

        let good = Data(#"{"translations":[{"text":"Un"},{"text":"Deux"}]}"#.utf8)
        #expect(try DeepLRequest.batchTexts(from: good, expectedCount: 2) == ["Un", "Deux"])
        #expect(throws: (any Error).self) { _ = try DeepLRequest.batchTexts(from: good, expectedCount: 3) }
        #expect(throws: (any Error).self) {
            _ = try DeepLRequest.batchRequests([String(repeating: "界", count: 45_000)], for: context, key: "fixture-key", model: .quality)
        }
    }
}
