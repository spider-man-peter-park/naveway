import Foundation
import Testing
@testable import Naveway

struct TranslationStreamActivityTests {
    @Test func normalizedEditRejectsEarlierPreviewResultAndHistoryEntry() throws {
        let sent = TranslationContext(text: "Café", provider: .apple, sourceLanguage: .french, target: .english)
        let edited = TranslationContext(text: "Cafe\u{301}", provider: .apple, sourceLanguage: .french, target: .english)
        let request = TranslationRequest(context: sent)
        var activity = TranslationActivity()
        activity.start(request)
        activity.receive(.init(text: "stale"), for: request, in: edited)
        #expect(activity.preview == nil)
        #expect(activity.finish(.init(text: "stale"), for: request, in: edited) == nil)
        activity.start(request)
        let result = activity.finish(.init(text: "Coffee"), for: request, in: sent)
        let entry = try #require(result)
        let presentation = TranslationPresentation.current(entry, sent)
        #expect(presentation.visible(for: edited) == nil)
        #expect(presentation.visible(for: sent) == presentation)
    }

    @Test func previewsAreTransientAndOnlyMatchingFinalResultsBecomeHistoryEntries() throws {
        let context = TranslationContext(text:"Hello",provider:.apple,sourceLanguage:.english,target:.french,
                                         externalService:.init(id:"bob.fixture",title:"Fixture"))
        let changed = TranslationContext(text:"Changed",provider:.apple,sourceLanguage:.english,target:.french)
        let first = TranslationRequest(context:context)
        let replacement = TranslationRequest(context:context)
        var activity = TranslationActivity()
        var history = TranslationHistory()
        activity.start(first)
        activity.receive(.init(text:"B"),for:first,in:context)
        #expect(activity.preview?.text == "B")
        activity.start(replacement)
        activity.receive(.init(text:"stale"),for:first,in:context)
        activity.receive(.init(text:"wrong input"),for:replacement,in:changed)
        #expect(activity.preview == nil)
        #expect(activity.finish(.init(text:"stale final"),for:first,in:context) == nil)
        activity.receive(.init(text:"Bon"),for:replacement,in:context)
        #expect(history.entries.isEmpty && activity.preview?.text == "Bon")
        let finished = activity.finish(.init(text:"Bonjour",detectedSourceLanguage:"en",reportedTargetLanguage:"fr",format:.markdown),
                                                  for:replacement,in:context)
        let result = try #require(finished)
        history.record(source:result.source,result:result.result,provider:result.provider,language:result.language,
                       sourceLanguage:result.sourceLanguage,format:result.format ?? .plain)
        #expect(history.entries.map(\.result) == ["Bonjour"])
        #expect(result.provider == "Fixture [bob.fixture]" && result.format == .markdown)
        #expect(activity.preview == nil && activity.request == nil)
        #expect(activity.finish(.init(text:"duplicate"),for:replacement,in:context) == nil)
        activity.start(first)
        activity.receive(.init(text:"temporary"),for:first,in:context)
        activity.cancel()
        #expect(activity.finish(.init(text:"late"),for:first,in:context) == nil)
        #expect(history.entries.count == 1)
    }
}
