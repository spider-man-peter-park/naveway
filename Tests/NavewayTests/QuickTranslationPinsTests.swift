import Foundation
import Testing
@testable import Naveway

@MainActor
struct QuickTranslationPinsTests {
    private typealias Service = TranslationComparisonService
    private let primary = TranslationContext(text: "Controlled text", provider: .apple, sourceLanguage: .english,
                                             target: .french, automaticallySelectedTarget: true)
    private let first = Service.Identity(id: "bob.fixture.one", title: "One")
    private let second = Service.Identity(id: "bob.fixture.two", title: "Two")

    @Test func languagePickersAndPinnedServicesWrapWithinTheCurrentWidth() {
        let sizes = [CGSize(width: 208, height: 24), CGSize(width: 180, height: 24),
                     CGSize(width: 93, height: 21), CGSize(width: 93, height: 21), CGSize(width: 900, height: 21)]
        let narrow = WrappingControls.Arrangement(sizes: sizes, width: 317)
        #expect(narrow.frames.count == sizes.count)
        #expect(narrow.frames.allSatisfy { $0.maxX <= 317 && $0.maxY <= narrow.size.height })
        #expect(narrow.frames[0].maxY < narrow.frames[1].minY)
        #expect(narrow.frames[1].minY == narrow.frames[2].minY)
        #expect(narrow.frames[3].minY > narrow.frames[2].maxY)
        #expect(narrow.frames.last?.width == 317)
        let wide = WrappingControls.Arrangement(sizes: Array(sizes.prefix(4)), width: 592)
        #expect(wide.size == CGSize(width: 592, height: 24))
        #expect(wide.frames.allSatisfy { $0.minY == 0 })
    }

    private actor Calls {
        var requests: [String: [TranslationComparisonRequest]] = [:]
        func record(_ id: String, _ request: TranslationComparisonRequest) { requests[id, default: []].append(request) }
    }

    private func pins(_ services: [Service.Identity]) -> QuickTranslationPins {
        var value = QuickTranslationPins()
        for service in services { value.set(service.id, pinned: true) }
        return value
    }

    private func waitFor(_ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }

    @Test func managingPinsKeepsSavedOrderAndSearchesNamesAndIDsWithoutDuplicates() {
        let locale = Locale(identifier: "zh-Hans")
        let firstCopy = Service.Identity(id: first.id, title: "Écho 测试")
        let secondCopy = Service.Identity(id: second.id, title: firstCopy.title)
        let services = [firstCopy, primary.quickService, firstCopy, secondCopy]
        let missing = Service.Identity(id: "bob.example.unavailable", title: "Missing")
        let saved = pins([secondCopy, missing])
        let all = saved.rows(in: services, matching: "  ", locale: locale)
        #expect(all.map(\.id) == [second.id, missing.id, first.id, primary.quickService.id])
        #expect(all.map(\.pinned) == [true, true, false, false])
        #expect(all[1].service == nil)
        for term in ["echo", "测试", "  FIXTURE.  "] {
            let matches = saved.rows(in: services, matching: term, locale: locale)
            #expect(matches.map(\.id) == [secondCopy.id, firstCopy.id])
        }
        #expect(saved.rows(in: services, matching: "two", locale: locale).map(\.id) == [second.id])
        #expect(saved.rows(in: services, matching: "unavailable", locale: locale).map(\.id) == [missing.id])
        #expect(saved.rows(in: services, matching: "not present", locale: locale).isEmpty)
    }

    @Test func rearrangingPinsPreservesUnavailableSlotsAndNeverSelectsAnExtraService() {
        let apple = primary.quickService
        var saved = pins([first, apple, second])
        for move in [(first.id, -1), (second.id, 1), ("bob.test.unknown", 1), (apple.id, Int.max)] {
            saved.move(move.0, by: move.1)
        }
        #expect(saved.ids == [first.id, apple.id, second.id])
        saved.move(second.id, by: -1)
        let restored = QuickTranslationPins(data: saved.data)
        #expect(restored.ids == [first.id, second.id, apple.id])
        #expect(restored.available(in: [apple, second]) == [second, apple])
        #expect(restored.available(in: [apple, second, first]) == [first, second, apple])
        #expect(!restored.shouldTranslateOnOpen(primary))
        saved.move(first.id, by: 1)
        saved.set(first.id, pinned: false)
        #expect(saved.ids == [second.id, apple.id])
    }

    @Test func pinsAreIndependentOfComparisonAndRetainTemporarilyMissingServices() throws {
        let apple = primary.quickService
        var value = pins([second, apple, first, second])
        value.set("untrusted", pinned: true)
        let restored = QuickTranslationPins(data: value.data)
        #expect(restored.ids == [second.id, apple.id, first.id])
        #expect(restored.available(in: [first, apple]) == [apple, first])
        #expect(restored.available(in: [first, second, apple, first]) == [second, apple, first])
        #expect(!restored.shouldTranslateOnOpen(primary))
        value.set(apple.id, pinned: false)
        #expect(value.shouldTranslateOnOpen(primary))
        let remote = TranslationContext(text: "Text", provider: .apple, sourceLanguage: nil, target: .french, externalService: first)
        #expect(!value.shouldTranslateOnOpen(remote))
        #expect(!value.shouldTranslateOnOpen(.init(text: "Text", provider: .deepLFree, sourceLanguage: nil, target: .french)))
        #expect(ComparisonPreferences().ids == [apple.id])
    }

    @Test func aProfileRoundTripPreservesPinsAndInvalidBackupsCannotAddDestinations() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = QuickTranslationPins.key
        let original = pins([first, BuiltInComparisonServices.identity(for: .deepLPro)])
        defaults.set(original.data, forKey: key)
        let captured = TranslationSettingsProfile.capture(from: defaults)
        #expect(captured.values[key] == .bytes(original.data))
        defaults.removeObject(forKey: key)
        try captured.apply(to: defaults)
        let older = TranslationSettingsProfile(values: captured.values.filter { $0.key != key })
        try older.apply(to: defaults)
        for invalid in [[first.id, first.id], ["bob."], ["bob.not a service"], ["https://fixture.invalid"], ["naveway.built-in.Fake"]] {
            let encoded = try JSONEncoder().encode(invalid)
            #expect(throws: SettingsBackupError.invalidContents) {
                try TranslationSettingsProfile(values: [key: .bytes(encoded)]).apply(to: defaults)
            }
        }
        #expect(defaults.data(forKey: key) == original.data)
    }

    @Test func onlyTheExplicitlyRequestedServiceReceivesTheCurrentDirectionOnce() async throws {
        let calls = Calls()
        let services = [first, second].map { identity in
            Service(identity: identity) { request in
                await calls.record(identity.id, request)
                return .init(text: identity.title + " translated", detectedSourceLanguage: "en",
                             reportedTargetLanguage: request.targetLanguage, format: .markdown, reasoning: "Fixture")
            }
        }
        let model = QuickTranslationRuns()
        let selected = pins([first, second])
        try model.start(first, for: primary, pins: .init(), plugins: services)
        try model.start(first, for: primary, pins: selected, plugins: [])
        try model.start(.init(id: first.id, title: "Wrong identity"), for: primary, pins: selected, plugins: services)
        #expect(model.runs.isEmpty)
        #expect(await calls.requests.isEmpty)
        try model.start(first, for: primary, pins: selected, plugins: services)
        try model.start(first, for: primary, pins: selected, plugins: services)
        try await waitFor { !model.running }
        let received = await calls.requests
        #expect(received.count == 1 && received[first.id]?.count == 1)
        let sent = try #require(received[first.id]?.first)
        #expect(sent.text == primary.text && sent.sourceLanguage == "en" && sent.targetLanguage == "fr")
        #expect(sent.automaticallySelectedTarget)
        let output = try #require(model.runs.first?.output)
        #expect(output.entry.result == "One translated" && output.entry.format == .markdown)
        #expect(output.reasoning == "Fixture" && output.reasoningServiceID == first.id)
        #expect(output.entry.source == primary.text && output.entry.provider == "One [bob.fixture.one]")
        #expect(model.runs.first?.base == primary)
        model.reset()
        #expect(model.runs.isEmpty)
        #expect(await calls.requests == received)
    }

    @Test func failedSecondaryRequestLeavesTheOtherResultIntactAndCanRetry() async throws {
        let model = QuickTranslationRuns()
        let selected = pins([first, second])
        let good = Service(identity: first) { _ in .init(text: "Ready") }
        let bad = Service(identity: second) { _ in .init(text: "   ") }
        try model.start(first, for: primary, pins: selected, plugins: [good, bad])
        try model.start(second, for: primary, pins: selected, plugins: [good, bad])
        try await waitFor { !model.running }
        #expect(model.runs.map(\.service) == [second, first])
        #expect(model.runs.first?.error != nil && model.runs.last?.output?.entry.result == "Ready")
        let retry = Service(identity: second) { _ in .init(text: "New result") }
        try model.start(second, for: primary, pins: selected, plugins: [good, retry])
        try await waitFor { !model.running }
        #expect(model.runs.compactMap { $0.output?.entry.result } == ["New result", "Ready"])
        model.keepOnly([second])
        #expect(model.runs.map(\.service) == [second])
        model.keepOnly([])
        #expect(model.runs.isEmpty)
    }

    @Test func removingAStreamingServiceDropsLateCallbacksEvenAfterRetry() async throws {
        let model = QuickTranslationRuns()
        let selected = pins([first])
        let old = Service(identity: first, streaming: { _, progress in
            await progress?(.init(text: "Partial"))
            try? await Task.sleep(for: .seconds(2))
            await progress?(.init(text: "Late preview"))
            return .init(text: "Late final")
        })
        try model.start(first, for: primary, pins: selected, plugins: [old])
        try await waitFor { model.runs.first?.activity.preview?.text == "Partial" }
        let stale = try #require(model.runs.first?.request)
        model.keepOnly([])
        #expect(model.runs.isEmpty && !model.running)
        let replacement = Service(identity: first) { _ in .init(text: "Current") }
        try model.start(first, for: primary, pins: selected, plugins: [replacement])
        model.complete(.init(text: "Late final"), for: stale)
        model.fail("Translation Failed", for: stale)
        try await waitFor { !model.running }
        #expect(model.runs.first?.output?.entry.result == "Current")
        #expect(model.runs.first?.activity.preview == nil && model.runs.first?.error == nil)
    }

    @Test func appleOnlyStartsManuallyAndStaleResultsCannotReplaceTheNextTranslation() throws {
        let model = QuickTranslationRuns()
        let apple = BuiltInComparisonServices.identity(for: .apple)
        let selected = pins([apple])
        try model.start(apple, for: primary, pins: selected, plugins: [])
        #expect(!model.running)
        let initial = TranslationContext(text: "First", provider: .deepLFree, sourceLanguage: .english, target: .french)
        try model.start(apple, for: initial, pins: selected, plugins: [])
        let old = try #require(model.runs.first?.request)
        #expect(old.context.provider == .apple && old.context.externalService == nil)
        model.reset()
        let next = TranslationContext(text: "Next", provider: .deepLFree, sourceLanguage: .english, target: .german)
        try model.start(apple, for: next, pins: selected, plugins: [])
        let current = try #require(model.runs.first?.request)
        model.complete(.init(text: "Stale"), for: old)
        #expect(model.running && model.runs.first?.output == nil)
        model.complete(.init(text: "Next result"), for: current)
        #expect(!model.running && model.runs.first?.output?.entry.language == "de")
        #expect(model.runs.first?.output?.entry.source == "Next")
    }

    @Test func invalidInputNeverReachesAWorker() throws {
        let model = QuickTranslationRuns()
        let service = Service(identity: first) { _ in
            Issue.record("Unexpected invocation")
            return .init(text: "Unexpected")
        }
        let selected = pins([first])
        for text in ["", "  ", String(repeating: "ü", count: 8_193)] {
            let input = TranslationContext(text: text, provider: .apple, sourceLanguage: nil, target: .chinese)
            #expect(throws: NavewayScriptRequest.Failure.self) {
                try model.start(first, for: input, pins: selected, plugins: [service])
            }
        }
        #expect(model.runs.isEmpty)
    }

    @Test func cancelledPrimaryCanRetryAfterReorderingWithoutResendingTheFinishedService() async throws {
        let model = QuickTranslationRuns()
        let calls = Calls()
        let start = try group([first, second])
        let moved = try group([second, first])
        let slow = Service(identity: first, streaming: { request, preview in
            await calls.record("primary", request)
            await preview?(.init(text: "Unfinished"))
            try await Task.sleep(for: .seconds(10))
            return .init(text: "Old")
        })
        let ready = Service(identity: second) { request in
            await calls.record("other", request)
            return .init(text: "Complete")
        }
        try model.submit(start, for: primary, plugins: [slow, ready])
        try await waitFor { model.primary?.activity.preview != nil && model.runs.last?.output != nil }
        let pending = try #require(model.primary)
        let other = try #require(model.runs.last?.output?.entry.id)
        model.cancelOrClose(pending)
        #expect(!model.running && model.primary?.cancelled == true)
        #expect(model.primary?.activity.preview == nil && model.primary?.error == nil)
        model.reconcile(moved, availablePins: [])
        #expect(model.runs.map(\.service) == [second, first])
        let retry = Service(identity: first) { request in
            await calls.record("primary", request)
            return .init(text: "Retried")
        }
        try model.start(first, for: primary, pins: .init(), plugins: [ready, retry], group: moved)
        model.complete(.init(text: "Stale"), for: pending.request)
        model.fail("Translation Failed", for: pending.request)
        try await waitFor { !model.running }
        let sent = await calls.requests
        #expect(sent["primary"]?.count == 2 && sent["other"]?.count == 1)
        #expect(sent["primary"]?.allSatisfy { $0.text == primary.text && $0.sourceLanguage == "en" &&
            $0.targetLanguage == "fr" && $0.automaticallySelectedTarget } == true)
        #expect(model.runs.first?.output?.entry.id == other)
        #expect(model.primary?.output?.entry.result == "Retried" && model.primary?.id != pending.id)
    }

    @Test func lateCardActionsCannotCloseACompletedRequestOrCancelItsReplacement() throws {
        let model = QuickTranslationRuns()
        let apple = primary.quickService
        let selection = try group([apple])
        try model.submit(selection, for: primary, plugins: [])
        let pending = try #require(model.primary)
        model.complete(.init(text: "Complete"), for: pending.request)
        model.cancelOrClose(pending)
        let finished = try #require(model.primary)
        #expect(finished.output?.entry.result == "Complete" && !finished.cancelled)
        try model.start(apple, for: primary, pins: .init(), plugins: [], group: selection)
        let current = try #require(model.primary)
        model.cancelOrClose(pending)
        model.cancelOrClose(finished)
        #expect(current.id != pending.id && model.primary?.running == true)
        model.cancelOrClose(current)
        model.cancelOrClose(current)
        let cancelled = try #require(model.primary)
        #expect(cancelled.cancelled && !model.running)
        try model.start(apple, for: primary, pins: .init(), plugins: [], group: selection)
        model.cancelOrClose(cancelled)
        #expect(model.primary?.running == true && model.primary?.id != current.id)
        model.reset()
    }

    @Test func cancellingAllLeavesEachCardRetryableWhileTheOriginalPrimaryOwnsHistory() async throws {
        let model = QuickTranslationRuns()
        let apple = primary.quickService
        let selection = try group([apple, first])
        let plugin = Service(identity: first) { _ in .init(text: "Manual retry") }
        try model.submit(selection, for: primary, plugins: [plugin])
        let submitted = model.runs.map(\.id)
        model.cancelRunning()
        model.cancelRunning()
        #expect(model.runs.map(\.id) == submitted && model.runs.allSatisfy(\.cancelled))
        try model.start(first, for: primary, pins: .init(), plugins: [plugin], group: selection)
        try await waitFor { !model.running }
        #expect(model.primary?.cancelled == true && model.primary?.output == nil)
        let manual = try #require(model.runs.last?.output?.entry)
        try model.start(apple, for: primary, pins: .init(), plugins: [], group: selection)
        let current = try #require(model.primary)
        model.complete(.init(text: "Primary retry"), for: current.request)
        #expect(model.primary?.output?.entry.result == "Primary retry")
        #expect(model.runs.last?.output?.entry.id == manual.id)
    }

    @Test func cancellationOfAPinnedOrOnDemandServiceKeepsThePrimaryAndAllowsClosing() async throws {
        let model = QuickTranslationRuns()
        let apple = primary.quickService
        let selected = pins([second])
        let selection = try group([apple, first], pinned: [second], onDemand: [first])
        let manual = [first, second].map { identity in
            Service(identity: identity) { _ in .init(text: identity.title) }
        }
        try model.submit(selection, for: primary, plugins: manual)
        let original = try #require(model.primary)
        for service in [first, second] {
            try model.start(service, for: primary, pins: selected, plugins: manual, group: selection)
            let pending = try #require(model.runs.last)
            model.cancelOrClose(pending)
            let cancelled = try #require(model.runs.last)
            #expect(cancelled.cancelled && cancelled.service == service && !cancelled.isPrimary)
            #expect(model.running && model.primary?.id == original.id)
            try model.start(service, for: primary, pins: selected, plugins: manual, group: selection)
            try await waitFor { model.runs.last?.output != nil }
            let retry = try #require(model.runs.last)
            #expect(!retry.isPrimary && retry.output?.entry.result == service.title)
            model.cancelOrClose(retry)
            #expect(model.runs.map(\.id) == [original.id])
        }
        model.complete(.init(text: "Primary"), for: original.request)
        #expect(model.primary?.output?.entry.result == "Primary")
    }

    @Test func closingACancelledCardAndRemovingAServiceRejectLateCallbacks() throws {
        let model = QuickTranslationRuns()
        let apple = primary.quickService
        let selection = try group([apple])
        for removeService in [false, true] {
            try model.submit(selection, for: primary, plugins: [])
            let pending = try #require(model.primary)
            model.cancelOrClose(pending)
            if removeService {
                model.reconcile(try group([]), availablePins: [])
            } else {
                let cancelled = try #require(model.primary)
                model.cancelOrClose(cancelled)
            }
            model.complete(.init(text: "Stale"), for: pending.request)
            model.fail("Translation Failed", for: pending.request)
            #expect(model.runs.isEmpty && !model.running)
        }
    }
}

extension QuickTranslationPinsTests {
    private func group(_ order: [Service.Identity], available: [Service.Identity]? = nil,
                       pinned: [Service.Identity] = [], onDemand: [Service.Identity] = []) throws -> QuickTranslationGroup {
        var preferences = ComparisonPreferences(data: try JSONEncoder().encode(order.map(\.id)))
        for service in onDemand { preferences.setOptions(.init(onDemand: true), for: service.id) }
        return QuickTranslationGroup(preferences: preferences, services: available ?? order, pins: pins(pinned))
    }

    @Test func groupSelectionKeepsOrderLimitsAndUnavailableSlotsWithoutAddingRecipients() throws {
        let others = (1...13).map { Service.Identity(id: "bob.fixture.id\($0)", title: "Other \($0)") }
        let order = [second, first, second, primary.quickService] + others
        let selection = try group(order, available: [primary.quickService, first, second] + others.dropFirst(),
                                  pinned: [first], onDemand: [first, primary.quickService])
        #expect(selection.selected == [second, first, primary.quickService] + others[1...8])
        #expect(selection.unavailable == [others[0].id])
        #expect(selection.automatic == [second] + others[1...8])
        #expect(selection.onDemand == [primary.quickService])
        let empty = try group([], available: [primary.quickService])
        #expect(empty.selected.isEmpty && empty.automatic.isEmpty)
    }

    @Test func groupModeIsOptInAndRestoresWithoutOverwritingTheSingleService() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = QuickTranslationGroup.enabledKey
        #expect(!defaults.bool(forKey: key))
        let order = try JSONEncoder().encode([second.id, first.id])
        defaults.set(first.id, forKey: "translation.quickService")
        defaults.set(true, forKey: key)
        defaults.set(order, forKey: ComparisonPreferences.orderKey)
        let profile = TranslationSettingsProfile.capture(from: defaults)
        defaults.removePersistentDomain(forName: name)
        try profile.apply(to: defaults)
        #expect(defaults.bool(forKey: key))
        #expect(defaults.data(forKey: ComparisonPreferences.orderKey) == order)
        try TranslationSettingsProfile(values: [key: .flag(false)]).apply(to: defaults)
        #expect(defaults.string(forKey: "translation.quickService") == first.id)
        #expect(throws: SettingsBackupError.invalidContents) {
            try TranslationSettingsProfile(values: ["translation.quickService": .text(QuickTranslationGroup.pickerID)]).apply(to: defaults)
        }
    }

    @Test func manualOnlyGroupWaitsForExplicitRequestsAndNeverCreatesAPrimary() async throws {
        let model = QuickTranslationRuns()
        let apple = primary.quickService
        let calls = Calls()
        let selection = try group([apple, second], pinned: [apple], onDemand: [second])
        let plugins = [first, second].map { identity in
            Service(identity: identity) { request in
                await calls.record(identity.id, request)
                return .init(text: identity.title)
            }
        }
        let selectedPins = pins([apple])
        try model.submit(selection, for: primary, plugins: plugins)
        try model.start(first, for: primary, pins: selectedPins, plugins: plugins, group: selection)
        #expect(model.runs.isEmpty)
        try model.start(second, for: primary, pins: selectedPins, plugins: plugins, group: selection)
        try model.start(apple, for: primary, pins: selectedPins, plugins: plugins, group: selection)
        let request = try #require(model.runs.first?.request)
        #expect(request.context == primary)
        model.complete(.init(text: "Apple result"), for: request)
        try await waitFor { !model.running }
        #expect(model.primary == nil)
        #expect(model.runs.compactMap { $0.output?.entry.result } == ["Apple result", "Two"])
        let received = await calls.requests
        #expect(received.count == 1 && received[second.id]?.count == 1)
    }

    @Test func groupRequestsOverlapAndRetainDirectionAndPriorityWhenReordered() async throws {
        let model = QuickTranslationRuns()
        let calls = Calls()
        let selection = try group([second, first])
        let plugins = [first, second].map { identity in
            Service(identity: identity) { request in
                await calls.record(identity.id, request)
                let deadline = ContinuousClock.now + .seconds(2)
                while await calls.requests.count < 2 {
                    guard ContinuousClock.now < deadline else { throw CancellationError() }
                    try await Task.sleep(for: .milliseconds(5))
                }
                return .init(text: identity.title)
            }
        }
        try model.submit(selection, for: primary, plugins: plugins)
        let initial = model.runs.map(\.id)
        try model.submit(selection, for: primary, plugins: plugins)
        #expect(model.runs.map(\.id) == initial)
        #expect(model.runs.map(\.service) == [second, first])
        model.reconcile(try group([first, second]), availablePins: [])
        try await waitFor { !model.running }
        let requests = await calls.requests.values.flatMap { $0 }
        #expect(requests.count == 2 && Set(requests.map(\.id)).count == 2)
        #expect(requests.allSatisfy {
            $0.text == primary.text && $0.sourceLanguage == "en" && $0.targetLanguage == "fr" && $0.automaticallySelectedTarget
        })
        #expect(model.runs.compactMap { $0.output?.entry.result } == ["One", "Two"])
        let original = try #require(model.primary?.output?.entry)
        #expect(original.result == "Two")
        model.reconcile(try group([first], onDemand: [first]), availablePins: [second])
        #expect(model.primary?.output?.entry.id == original.id)
        model.reconcile(try group([first]), availablePins: [])
        #expect(model.primary == nil && model.runs.map(\.service) == [first])
    }

    @Test func retryingTheFirstFailureDoesNotRedispatchOrReplaceOtherResults() async throws {
        let selection = try group([first, second])
        let model = QuickTranslationRuns()
        let bad = Service(identity: first) { _ in .init(text: "") }
        let good = Service(identity: second) { _ in .init(text: "Ready") }
        try model.submit(selection, for: primary, plugins: [bad, good])
        try await waitFor { !model.running }
        #expect(model.primary?.error != nil && model.primary?.output == nil)
        let other = try #require(model.runs.last?.output?.entry)
        let retry = Service(identity: first) { _ in .init(text: "Retried") }
        try model.start(first, for: primary, pins: .init(), plugins: [retry], group: selection)
        try await waitFor { !model.running }
        #expect(model.primary?.output?.entry.result == "Retried")
        #expect(model.runs.last?.output?.entry.id == other.id)
        let pinned = try group([first, second], pinned: [first])
        try model.start(first, for: primary, pins: pins([first]), plugins: [retry], group: pinned)
        try await waitFor { !model.running }
        #expect(model.primary == nil)
    }

    @Test func cancellingUnfinishedRequestsKeepsSuccessAndRejectsLateResults() async throws {
        let model = QuickTranslationRuns()
        let apple = primary.quickService
        let selection = try group([apple, first, second])
        let ready = Service(identity: first) { _ in .init(text: "Ready") }
        let pending = Service(identity: second, streaming: { _, preview in
            await preview?(.init(text: "Partial"))
            try await Task.sleep(for: .seconds(10))
            return .init(text: "Late")
        })
        try model.submit(selection, for: primary, plugins: [ready, pending])
        try await waitFor { model.runs[1].output != nil && model.runs[2].activity.preview != nil }
        let old = try #require(model.primary?.request)
        model.cancelRunning()
        #expect(!model.running && model.runs.map(\.service) == [apple, first, second])
        #expect(model.runs.filter(\.cancelled).map(\.service) == [apple, second])
        #expect(model.runs.allSatisfy { $0.activity.preview == nil })
        #expect(model.runs[1].output?.entry.result == "Ready")
        model.complete(.init(text: "Stale"), for: old)
        #expect(model.primary?.cancelled == true && model.primary?.output == nil)
        try model.submit(try group([apple]), for: primary, plugins: [])
        let current = try #require(model.primary?.request)
        model.complete(.init(text: "Stale"), for: old)
        #expect(model.running && model.primary?.output == nil)
        model.complete(.init(text: "Current"), for: current)
        #expect(model.primary?.output?.entry.result == "Current")
        model.reset()
        #expect(model.primary == nil && model.runs.isEmpty)
    }

    @Test func groupRefusesInvalidInputBeforeStartingAnyService() throws {
        let model = QuickTranslationRuns()
        let selection = try group([first])
        let plugin = Service(identity: first) { _ in
            Issue.record("Unexpected invocation")
            return .init(text: "Unexpected")
        }
        let same = TranslationContext(text: "Test", provider: .apple, sourceLanguage: .english, target: .english)
        try model.submit(selection, for: same, plugins: [plugin])
        try model.start(first, for: same, pins: .init(), plugins: [plugin], group: selection)
        for text in ["", "  ", String(repeating: "ü", count: 8_193)] {
            let input = TranslationContext(text: text, provider: .apple, sourceLanguage: nil, target: .chinese)
            #expect(throws: NavewayScriptRequest.Failure.self) {
                try model.submit(selection, for: input, plugins: [plugin])
            }
        }
        #expect(model.runs.isEmpty)
    }
}
