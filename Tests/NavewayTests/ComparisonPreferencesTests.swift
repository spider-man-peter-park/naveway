import Foundation
import Testing
@testable import Naveway

struct ComparisonPreferencesTests {
    @Test func orderSurvivesRelaunchAndFiltersUnavailableServices() {
        let available = ["apple", "remote", "bob.fixture"]
        var choices = ComparisonPreferences(data: Data(), fallback: "apple")
        choices.set("bob.fixture", enabled: true, available: available)
        choices.set("remote", enabled: true, available: available)
        choices.move("bob.fixture", by: -1, available: available)
        let restored = ComparisonPreferences(data: choices.data, fallback: "apple")
        #expect(restored.selected(available: available) == ["bob.fixture", "apple", "remote"])
        #expect(restored.selected(available: ["apple", "remote"]) == ["apple", "remote"])
        choices.set("bob.fixture", enabled: false, available: available)
        #expect(choices.selected(available: available) == ["apple", "remote"])
    }

    @Test func discoveryCannotDropPersistedExternalSelection() {
        let available = ["apple", "remote", "bob.fixture"]
        var choices = ComparisonPreferences(data: Data(), fallback: "apple")
        choices.set("bob.fixture", enabled: true, available: available)
        choices.move("bob.fixture", by: -1, available: available)
        var restored = ComparisonPreferences(data: choices.data, fallback: "apple")
        restored.set("apple", enabled: false, available: nil)
        restored.move("apple", by: -1, available: nil)
        #expect(restored.selected(available: available) == ["bob.fixture", "apple"])
    }

    @MainActor @Test func returnsEarlyAppleResponsesAndRejectsReplacedRequests() async throws {
        let gate = ComparisonAppleResult()
        let stale = UUID()
        let fresh = UUID()
        gate.prepare(stale)
        let waiting = Task { try await gate.value(for: stale) }
        await Task.yield()
        gate.prepare(fresh)
        gate.complete(stale, with: .success(.init(text: "superseded")))
        gate.complete(fresh, with: .success(.init(text: "latest", detectedSourceLanguage: "en")))
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(try await gate.value(for: fresh).text == "latest")
        gate.cancel(fresh)
        await #expect(throws: CancellationError.self) { try await gate.value(for: fresh) }
    }
}
