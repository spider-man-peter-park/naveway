import Foundation
import Testing
@testable import Naveway

struct TranslationComparisonTests {
    private struct Unavailable: LocalizedError {
        let errorDescription: String? = "Service unavailable"
    }

    private actor StreamedResults {
        private(set) var results: [TranslationComparisonResult] = []

        func append(_ result: TranslationComparisonResult) { results.append(result) }
    }

    @Test func selectsTwelveDistinctServicesAndRejectsDuplicatesAndInvalidCounts() throws {
        let services = (1...13).map { service("S\($0)") }
        let allowed = try TranslationComparisonSelection(Array(services.prefix(12)))
        #expect(allowed.services.count == 12)
        #expect(throws: TranslationComparisonSelection.SelectionError.empty) {
            _ = try TranslationComparisonSelection([])
        }
        #expect(throws: TranslationComparisonSelection.SelectionError.tooMany(13)) {
            _ = try TranslationComparisonSelection(services)
        }
        #expect(throws: TranslationComparisonSelection.SelectionError.duplicate("S1")) {
            _ = try TranslationComparisonSelection([services[0], services[0]])
        }
    }

    @Test func returnsInSelectionOrderWhileKeepingPartialResultsAndProvenance() async throws {
        let captured = StreamedResults()
        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: "en", targetLanguage: "fr")
        let choice = try TranslationComparisonSelection([
            service("Apple") { _ in .init(text: "bonjour", detectedSourceLanguage: "en-US") },
            service("Unavailable") { _ in throw Unavailable() },
            service("Cancelled") { _ in throw CancellationError() },
            service("Empty") { _ in .init(text: "   ") },
        ])
        let results = await TranslationComparison.run(request, using: choice) { await captured.append($0) }

        #expect(results.map(\.id) == ["Apple", "Unavailable", "Cancelled", "Empty"])
        #expect(results.map(\.request) == [request, request, request, request])
        #expect(results.map(\.outcome) == [
            .translated(.init(text: "bonjour", detectedSourceLanguage: "en-US")),
            .failed("Service unavailable"), .cancelled, .failed("The service returned no translated text."),
        ])
        let streamed = await captured.results
        #expect(Set(streamed.map(\.id)) == Set(results.map(\.id)))
    }

    @Test func cancellationBeforeDispatchSkipsServices() async throws {
        let choice = try TranslationComparisonSelection([
            service("Apple") { _ in
                Issue.record("Cancelled comparisons must not contact a service before dispatch.")
                return .init(text: "bonjour")
            }
        ])
        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: nil, targetLanguage: "fr")
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TranslationComparison.run(request, using: choice)
        }
        let results = await operation.value
        #expect(results.map(\.outcome) == [.cancelled])
    }

    @Test func cancelledDirectTranslationCannotStartOrReturnALateResult() async {
        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: "en", targetLanguage: "fr")
        for cancelledAtStart in [true, false] {
            let adapter = service("fixture") { _ in
                #expect(!cancelledAtStart)
                withUnsafeCurrentTask { $0?.cancel() }
                return .init(text: "late")
            }
            let task = Task {
                if cancelledAtStart { withUnsafeCurrentTask { $0?.cancel() } }
                return try await adapter.translate(request)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test func comparisonPreservesTheTemplateAndArgumentsOfAProviderFailure() async throws {
        let request = TranslationComparisonRequest(text: "Fixture text", sourceLanguage: "en", targetLanguage: "fr")
        let selection = try TranslationComparisonSelection([
            service("DeepL Free") { _ in throw TranslationProviderError.requestFailed(429) },
        ])
        let results = await TranslationComparison.run(request, using: selection)
        let result = try #require(results.first)
        guard case .failed(var detail) = result.outcome else {
            Issue.record("The synthetic HTTP failure did not reach the comparison result.")
            return
        }
        #expect(detail.key == "DeepL returned HTTP %@. Check your key and plan.")
        detail.locale = Locale(identifier: "en")
        #expect(String(localized: detail) == "DeepL returned HTTP 429. Check your key and plan.")

        var credential = LocalizedStringResource(translationError: TranslationProviderError.credential(-25308))
        credential.locale = detail.locale
        #expect(String(localized: credential) == "Could not access the translation key in Keychain (-25308).")
    }

    @Test func onDemandServiceReceivesOnlyAnExplicitRequestWithTheSubmittedDirection() async throws {
        let calls = StreamedResults()
        let request = TranslationComparisonRequest(text: "A synthetic sentence", sourceLanguage: nil, targetLanguage: "fr",
                                                   automaticallySelectedTarget: true)
        let regular = service("regular")
        let manual = service("manual")
        let later = service("later")
        let plan = TranslationComparisonPlan(request: request, identities: [regular.identity, manual.identity, later.identity],
                                             onDemand: [manual.identity.id])
        let available = [regular, manual, later]
        let automatic = try TranslationComparisonSelection(plan.automatic.compactMap { identity in
            available.first { $0.identity == identity }
        })
        _ = await TranslationComparison.run(request, using: automatic) { await calls.append($0) }
        #expect(await calls.results.map(\.id).sorted() == ["later", "regular"])
        #expect(plan.requestOnDemand(regular.identity) == nil)
        #expect(plan.requestOnDemand(.init(id: "manual", title: "Different provider")) == nil)

        let oneTime = try #require(plan.requestOnDemand(manual.identity))
        #expect(oneTime.id != request.id)
        #expect(oneTime.text == request.text)
        #expect(oneTime.sourceLanguage == request.sourceLanguage)
        #expect(oneTime.targetLanguage == request.targetLanguage)
        #expect(oneTime.automaticallySelectedTarget)
        let results = await TranslationComparison.run(oneTime, using: try TranslationComparisonSelection([manual]))
        #expect(results.map(\.id) == ["manual"])
        #expect(results.map(\.request) == [oneTime])
        #expect(plan.automatic.map(\.id) == ["regular", "later"])
    }

    @Test func retriesJustTheFailedAutomaticServiceWithTheSameDirectionAndNewIdentity() async throws {
        let request = TranslationComparisonRequest(text: "One sentence", sourceLanguage: "en", targetLanguage: "fr",
                                                   automaticallySelectedTarget: true)
        let good = service("first")
        let failed = service("second") { _ in throw Unavailable() }
        let manual = service("third")
        let plan = TranslationComparisonPlan(request: request, identities: [good.identity, failed.identity, manual.identity],
                                             onDemand: [manual.identity.id])
        let initial = await TranslationComparison.run(request, using: try .init([good, failed]))
        let retry = try #require(plan.retry(initial[1]))
        #expect(retry.id != request.id && retry.text == request.text)
        #expect(retry.sourceLanguage == request.sourceLanguage && retry.targetLanguage == request.targetLanguage)
        #expect(retry.automaticallySelectedTarget)
        #expect(plan.automatic == [good.identity, failed.identity])
        #expect(plan.retry(initial[0]) == nil)
        #expect(plan.requestOnDemand(failed.identity) == nil)
        let recovered = service("second")
        let results = await TranslationComparison.run(retry, using: try .init([recovered]))
        #expect(results.map(\.id) == ["second"])
        #expect(results.first?.outcome == .translated(.init(text: "bonjour")))
        #expect(plan.retry(results[0]) == nil)
    }

    @Test func permitsRepeatedRetriesAfterCancellationButRejectsDifferentServicesAndInput() throws {
        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: nil, targetLanguage: "fr")
        let manual = service("optional").identity
        let plan = TranslationComparisonPlan(request: request, identities: [manual], onDemand: [manual.id])
        let once = try #require(plan.requestOnDemand(manual))
        let retry = try #require(plan.retry(.init(service: manual, request: once, outcome: .cancelled)))
        let again = try #require(plan.retry(.init(service: manual, request: retry, outcome: .failed("Offline"))))
        #expect(Set([request.id, once.id, retry.id, again.id]).count == 4)
        #expect(plan.retry(.init(service: .init(id: manual.id, title: "Changed"), request: retry, outcome: .cancelled)) == nil)
        for other in [
            TranslationComparisonRequest(text: "bonjour", sourceLanguage: nil, targetLanguage: "fr"),
            .init(text: "hello", sourceLanguage: "en", targetLanguage: "fr"),
            .init(text: "hello", sourceLanguage: nil, targetLanguage: "de"),
            .init(text: "hello", sourceLanguage: nil, targetLanguage: "fr", automaticallySelectedTarget: true)
        ] {
            #expect(plan.retry(.init(service: manual, request: other, outcome: .cancelled)) == nil)
        }
    }

    @Test func retryAndOnDemandRetainTheExactTextAndRegionalTarget() throws {
        let request = TranslationComparisonRequest(text: "Café", sourceLanguage: "fr", targetLanguage: "en",
                                                   systemTargetVariant: "en-CN")
        let id = service("manual").identity
        let plan = TranslationComparisonPlan(request: request, identities: [id], onDemand: [id.id])
        let once = try #require(plan.requestOnDemand(id))
        #expect(once.systemTargetVariant == "en-CN")
        let retry = try #require(plan.retry(.init(service: id, request: once, outcome: .cancelled)))
        #expect(retry.id != once.id && retry.systemTargetVariant == "en-CN")
        let edited = TranslationComparisonRequest(text: "Cafe\u{301}", sourceLanguage: "fr", targetLanguage: "en",
                                                  systemTargetVariant: "en-CN")
        var otherRegion = request
        otherRegion.systemTargetVariant = "en-FR"
        for changed in [edited, otherRegion] {
            #expect(plan.retry(.init(service: id, request: changed, outcome: .failed("Offline"))) == nil)
        }
    }

    @Test func lateFragmentsCannotReopenFinishedComparisonCards() {
        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: "en", targetLanguage: "fr")
        let id = service("primary").identity
        let fragment = TranslationComparisonResult(service: id, request: request, outcome: .streaming(.init(text: "bon")))
        let complete = TranslationComparisonResult(service: id, request: request, outcome: .translated(.init(text: "bonjour")))
        #expect(fragment.canReplace(nil) && complete.canReplace(fragment))
        #expect(!fragment.canRetry && !complete.canRetry)
        #expect(!fragment.canReplace(complete))
        let cancelled = TranslationComparisonResult(service: id, request: request, outcome: .cancelled)
        let failed = TranslationComparisonResult(service: id, request: request, outcome: .failed("Offline"))
        #expect(!fragment.canReplace(cancelled))
        #expect(!fragment.canReplace(failed))
        let later = TranslationComparisonRequest(text: "hello", sourceLanguage: "en", targetLanguage: "fr")
        let newer = TranslationComparisonResult(service: id, request: later, outcome: fragment.outcome)
        let other = TranslationComparisonResult(service: service("second").identity, request: request, outcome: fragment.outcome)
        #expect(!complete.canReplace(newer))
        #expect(!complete.canReplace(other))
    }

    private func service(
        _ name: String,
        translate: @escaping @Sendable (TranslationComparisonRequest) async throws -> TranslationComparisonPayload = {
            _ in .init(text: "bonjour")
        }
    ) -> TranslationComparisonService {
        TranslationComparisonService(identity: .init(id: name, title: name), translate: translate)
    }
}
