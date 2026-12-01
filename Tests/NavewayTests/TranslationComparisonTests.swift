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

    private func service(
        _ name: String,
        translate: @escaping @Sendable (TranslationComparisonRequest) async throws -> TranslationComparisonPayload = {
            _ in .init(text: "bonjour")
        }
    ) -> TranslationComparisonService {
        TranslationComparisonService(identity: .init(id: name, title: name), translate: translate)
    }
}
