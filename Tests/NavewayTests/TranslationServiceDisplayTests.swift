import Foundation
import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct TranslationServiceDisplayTests {
    private typealias Display = TranslationServiceDisplay
    private let plugin = "bob.fixture.service"

    @Test func streamingReasoningControlsKeepTheirServiceAndResultLabels() throws {
        let services = [
            TranslationComparisonService.Identity(id: "bob.example.first", title: "Same display name"),
            TranslationComparisonService.Identity(id: "bob.example.second", title: "Same display name")
        ]
        let locale = Locale(identifier: "en")
        let previews = services.map { service in
            QuickTranslationPreview(payload: .init(text: "**Result**", format: .markdown, reasoning: "Checking"),
                                    serviceID: service.id, textPointSize: 16,
                                    serviceName: service.choiceLabel(among: services, locale: locale)).body
        }
        #expect(previews.map(\.reasoningServiceID) == services.map(\.id))
        #expect(previews[0].reasoningAccessibilityLabel != previews[1].reasoningAccessibilityLabel)
        #expect(previews.allSatisfy { $0.text == "**Result**" && $0.reasoning == "Checking" && $0.format == .markdown })
        let anonymous = QuickTranslationPreview(payload: .init(text: "", reasoning: "Checking"),
                                                serviceID: nil, textPointSize: 16).body
        #expect(anonymous.reasoningAccessibilityLabel == Text("Model Reasoning"))
        #expect(anonymous.reasoningAccessibilityLabel != previews[0].reasoningAccessibilityLabel)
    }

    @MainActor
    private final class Store {
        var data = Data()
        var current: [String: Display.Current] = [:]

        func display(_ id: String, result: String) -> Display {
            Display(id: id, data: Binding(get: { self.data }, set: { self.data = $0 }),
                    current: Binding(get: { self.current[result] }, set: { self.current[result] = $0 }))
        }
    }

    @Test func fixedModesOnlyOverrideTheVisibleResult() {
        let store = Store()
        let first = store.display(plugin, result: "first")
        #expect(first.expanded)
        first.expansion.wrappedValue = false
        #expect(!first.expanded)
        #expect(store.data.isEmpty)
        let another = store.display(plugin, result: "another")
        #expect(another.expanded)
        first.mode.wrappedValue = .collapsed
        #expect(!first.expanded && !another.expanded)
        let saved = store.data
        another.expansion.wrappedValue = true
        #expect(another.expanded && !first.expanded)
        #expect(store.data == saved)
        #expect(!store.display(plugin, result: "retry").expanded)
        another.mode.wrappedValue = .expanded
        #expect(another.expanded)
        #expect(store.display(plugin, result: "next").expanded)
    }

    @Test func usingRememberKeepsWhatIsOnScreenAndSurvivesRelaunch() {
        let store = Store()
        let pinned = store.display(plugin, result: "pin")
        pinned.expansion.wrappedValue = false
        pinned.mode.wrappedValue = .remember
        #expect(!pinned.expanded)
        let comparison = store.display(plugin, result: "comparison")
        #expect(!comparison.expanded)
        comparison.expansion.wrappedValue.toggle()
        #expect(pinned.expanded)
        pinned.expansion.wrappedValue.toggle()

        let fresh = Store()
        fresh.data = store.data
        let primary = fresh.display(plugin, result: "primary")
        #expect(!primary.expanded && primary.mode.wrappedValue == .remember)
        primary.mode.wrappedValue = .expanded
        #expect(primary.expanded)
        #expect(fresh.display(plugin, result: "retry").expanded)
    }

    @Test func updatesDoNotOverwriteReasoningOrRunOnDemandForOtherViews() {
        let store = Store()
        let service = store.display(plugin, result: "first")
        let appleID = BuiltInComparisonServices.identity(for: .apple).id
        let apple = store.display(appleID, result: "apple")
        var preferences = ComparisonPreferences()
        preferences.setOptions(.init(onDemand: true, display: .collapsed), for: plugin)
        preferences.setReasoningExpanded(true, for: plugin)
        preferences.setOptions(.init(display: .remember, lastExpanded: false), for: appleID)
        store.data = preferences.optionsData
        #expect(!service.expanded && !apple.expanded)
        service.mode.wrappedValue = .remember
        service.expansion.wrappedValue = true
        #expect(service.expanded && !apple.expanded)
        let updated = ComparisonPreferences(optionsData: store.data)
        #expect(updated.options(for: plugin).onDemand)
        #expect(updated.options(for: plugin).reasoningExpanded == true)
        #expect(updated.options(for: appleID) == preferences.options(for: appleID))
        #expect(updated.options(for: plugin).initialExpansion)
    }

    @Test func quickAndComparisonMenusShareOnDemandWithoutClearingResultDisplay() {
        let store = Store()
        let quick = store.display(plugin, result: "quick")
        let comparison = store.display(plugin, result: "comparison")
        let other = store.display(BuiltInComparisonServices.identity(for: .apple).id, result: "apple")
        var invalidations = 0
        let shared = comparison.onDemand { invalidations += 1 }
        quick.mode.wrappedValue = .collapsed
        quick.expansion.wrappedValue = true
        quick.onDemand().wrappedValue = true
        #expect(shared.wrappedValue && !other.onDemand().wrappedValue)
        #expect(quick.expanded && !comparison.expanded)
        shared.wrappedValue = true
        #expect(invalidations == 0)
        shared.wrappedValue = false
        #expect(invalidations == 1 && !quick.onDemand().wrappedValue)
        #expect(quick.expanded && quick.mode.wrappedValue == .collapsed)
    }

    @Test func profileRestoresPersistentChoicesWithoutSavingOverridesOrChangingPins() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = BuiltInComparisonServices.identity(for: .deepLPro).id
        let store = Store()
        let temporary = store.display(first, result: "temporary")
        temporary.mode.wrappedValue = .collapsed
        temporary.expansion.wrappedValue = true
        let permanent = store.display(plugin, result: "remembered")
        permanent.mode.wrappedValue = .remember
        permanent.expansion.wrappedValue = false
        var pins = QuickTranslationPins()
        pins.set(plugin, pinned: true)
        defaults.set(pins.data, forKey: QuickTranslationPins.key)
        defaults.set(store.data, forKey: ComparisonPreferences.optionsKey)
        let profile = TranslationSettingsProfile.capture(from: defaults)
        defaults.removePersistentDomain(forName: domain)
        try profile.apply(to: defaults)
        let fresh = Store()
        fresh.data = try #require(defaults.data(forKey: ComparisonPreferences.optionsKey))
        #expect(!fresh.display(first, result: "new").expanded)
        #expect(!fresh.display(plugin, result: "restored").expanded)
        #expect(defaults.data(forKey: QuickTranslationPins.key) == pins.data)
        #expect(defaults.data(forKey: "translation.compare.serviceOrder") == nil)
    }
}
