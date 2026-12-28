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

    @Test func reorderingPreservesUnavailableChoicesAndRejectsStaleOrDuplicateRows() throws {
        let available = ["apple", "remote", "bob.new"]
        let order = try JSONEncoder().encode(["apple", "bob.offline", "remote"])
        var choices = ComparisonPreferences(data: order, fallback: "apple")
        choices.reorder(["remote", "bob.new"], available: available)
        choices.reorder(["remote", "remote"], available: available)
        #expect(choices.data == order)

        choices.reorder(["remote", "apple"], available: available)
        let restored = ComparisonPreferences(data: choices.data, fallback: "apple")
        #expect(restored.selected(available: available) == ["remote", "apple"])
        #expect(restored.selected(available: available + ["bob.offline"]) == ["remote", "bob.offline", "apple"])
    }

    @Test func togglingAvailableServicesKeepsAnUnavailableChoiceInItsSavedPosition() throws {
        let order = try JSONEncoder().encode(["apple", "bob.offline", "remote"])
        let available = ["apple", "remote", "bob.new"]
        var choices = ComparisonPreferences(data: order, fallback: "apple")
        choices.set("bob.new", enabled: true, available: available)
        choices.set("remote", enabled: false, available: available)
        choices.set("apple", enabled: true, available: available)

        let restored = ComparisonPreferences(data: choices.data, fallback: "apple")
        #expect(restored.ids == ["apple", "bob.offline", "bob.new"])
        #expect(restored.selected(available: available) == ["apple", "bob.new"])
        #expect(restored.selected(available: available + ["bob.offline"]) == restored.ids)
    }

    @Test func uncheckingAnUnavailableServiceFreesItsSelectionSlot() throws {
        let available = (1...12).map { "service.\($0)" }
        let existing = ["bob.offline"] + available.prefix(11)
        let order = try JSONEncoder().encode(existing)
        var choices = ComparisonPreferences(data: order)
        choices.set(available[11], enabled: true, available: available)
        #expect(choices.ids == existing)

        choices.set("bob.offline", enabled: false, available: available)
        choices.set(available[11], enabled: true, available: available)
        #expect(choices.ids == available)
    }

    @Test func reasoningExpansionPreservesLegacyServiceOptionsAndRemembersEachService() throws {
        let legacy = Data(#"{"bob.first":{"onDemand":true,"display":"Remember Last State","lastExpanded":false}}"#.utf8)
        var choices = ComparisonPreferences(optionsData: legacy)
        #expect(choices.options(for: "bob.first").reasoningExpanded == nil)
        choices.setReasoningExpanded(true, for: "bob.first")
        choices.setReasoningExpanded(true, for: "bob.second")

        var restored = ComparisonPreferences(optionsData: choices.optionsData)
        #expect(restored.options(for: "bob.first").reasoningExpanded == true)
        #expect(restored.options(for: "bob.first").onDemand)
        #expect(!restored.options(for: "bob.first").initialExpansion)
        restored.setReasoningExpanded(false, for: "bob.first")
        #expect(ComparisonPreferences(optionsData: restored.optionsData).options(for: "bob.first").reasoningExpanded == nil)
        #expect(restored.options(for: "bob.second").reasoningExpanded == true)
        #expect(restored.options(for: "bob.third").reasoningExpanded == nil)
    }

    @Test func serviceOptionsRoundTripWithoutRewritingOldOrderOrSendingToUnavailableServices() throws {
        let order = try JSONEncoder().encode(["bob.fixture", "apple", "bob.missing"])
        var choices = ComparisonPreferences(data: order, fallback: "apple")
        #expect(choices.options(for: "bob.fixture").initialExpansion)
        #expect(choices.onDemand(available: ["apple", "bob.fixture"]).isEmpty)
        choices.setOptions(.init(onDemand: true, display: .remember, lastExpanded: false), for: "bob.fixture")
        choices.setOptions(.init(onDemand: true), for: "bob.missing")
        choices.setOptions(.init(onDemand: true), for: "bob.unselected")
        choices.setOptions(.init(display: .collapsed), for: "apple")

        let restored = ComparisonPreferences(data: order, optionsData: choices.optionsData, fallback: "apple")
        #expect(restored.data == order)
        #expect(restored.selected(available: ["apple", "bob.fixture", "bob.unselected"]) == ["bob.fixture", "apple"])
        #expect(restored.onDemand(available: ["apple", "bob.fixture", "bob.unselected"]) == ["bob.fixture"])
        #expect(restored.options(for: "bob.fixture").display == .remember)
        #expect(!restored.options(for: "bob.fixture").initialExpansion)
        #expect(!restored.options(for: "apple").initialExpansion)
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
