import CodexMeterCore
import Foundation
import Observation
import Testing
@testable import Naveway

struct CodexRefreshRecoveryTests {
    @Test func backgroundReadsNeedConsentDemandAndAnAwakeSystem() {
        let policy = CodexAutomaticRefreshPolicy(optedIn: true, hasDemand: true, sleeping: false, pathAvailable: nil)
        #expect(policy.permitsAccountRead)
        var modified = policy
        modified.optedIn = false
        #expect(!modified.permitsAccountRead)
        modified = policy
        modified.hasDemand = false
        #expect(!modified.permitsAccountRead)
        modified = policy
        modified.sleeping = true
        #expect(!modified.permitsAccountRead)
        modified = policy
        modified.pathAvailable = false
        #expect(!modified.permitsAccountRead)
    }

    @Test func initialPathIsNotAReconnectAndFailuresExtendCooldown() {
        var events = RecoveryEventPolicy()
        let initial = events.pathChanged(available: true)
        #expect(!initial)
        _ = events.pathChanged(available: false)
        events.willSleep()
        let asleepReconnect = events.pathChanged(available: true)
        #expect(!asleepReconnect)
        let canRefreshOnWake = events.didWake()
        #expect(canRefreshOnWake)
        _ = events.pathChanged(available: false)
        let awakeReconnect = events.pathChanged(available: true)
        #expect(awakeReconnect)

        let now = Date(timeIntervalSince1970: 1_000)
        var gate = RecoveryRefreshGate(minimumInterval: 60, maximumBackoff: 900)
        gate.began(at: now)
        gate.finished(success: false)
        gate.finished(success: false)
        #expect(gate.delay(at: now.addingTimeInterval(75)) == 45)
        gate.finished(success: true)
        #expect(gate.delay(at: now.addingTimeInterval(75)) == 0)
    }

    @MainActor
    @Test func wakeAndReconnectReadOnlyTheSelectedProvider() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.showProvider(.cursor)
        fixture.showProvider(.deepseekHarness)
        fixture.showCodexQuota()
        fixture.providers.select(.cursor)
        fixture.recovery.networkPathChanged(available: true)
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.expectNoMoreReads([])

        fixture.recovery.systemDidWake()
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.waitForReads(["cursor"])
        try await fixture.expectNoMoreReads(["cursor"])

        fixture.recovery.systemWillSleep()
        fixture.providers.select(.deepseekHarness)
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.systemDidWake()
        try await fixture.expectNoMoreReads(["cursor"])
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.waitForReads(["cursor", "deepseekHarness"])
    }

    @MainActor
    @Test func changingSourceOrDisablingAutomaticRefreshCancelsPendingRecovery() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.showProvider(.cursor)
        fixture.showProvider(.deepseekHarness)
        fixture.providers.select(.cursor)
        fixture.recovery.systemDidWake()
        fixture.providers.select(.deepseekHarness)
        try await fixture.expectNoMoreReads([])

        // The initial available path establishes a baseline, even with opted-in consumers.
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.expectNoMoreReads([])
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.networkPathChanged(available: true)
        fixture.providers.setAutoRefresh(.deepseekHarness, false)
        try await fixture.expectNoMoreReads([])

        await fixture.providers.refresh(.deepseekHarness)
        let calls = await fixture.reads.values
        #expect(calls == ["deepseekHarness"])
    }

    @MainActor
    @Test func codexRecoversAllFeedsFromAQuotaMenuAndCoalescesConcurrentReads() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.showCodexQuota()
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.systemDidWake()
        try await fixture.expectNoMoreReads([])
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.waitForReads(["quota", "account", "logs"])

        let other = try RecoveryFixture()
        defer { other.close() }
        other.recovery.systemWillSleep()
        other.showCodexQuota()
        other.recovery.systemDidWake()
        await other.codex.refreshUsage()
        try await other.expectNoMoreReads(["quota", "account", "logs"])
    }

    @MainActor
    @Test func localOnlyWakeRecoversWithDefaultAccountOptOut() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.codex.updateRefresh(\.logSeconds, to: 30)
        fixture.codex.setMenuInserted(.tps, true)
        #expect(fixture.codex.automaticLocalRefresh && !fixture.codex.automaticRefresh)
        fixture.recovery.systemDidWake()
        fixture.recovery.systemDidWake()
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.expectNoMoreReads(["logs"])
        #expect(fixture.codex.readings.logs != nil)
    }

    @MainActor
    @Test func tokensOnlyReconnectRecoversOnceWithoutQuotaDemand() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.codex.updateRefresh(\.logSeconds, to: 30)
        fixture.codex.setMenuInserted(.todayTokens, true)
        fixture.codex.setAutomaticRefresh(true)
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.systemDidWake()
        try await fixture.expectNoMoreReads([])
        fixture.recovery.networkPathChanged(available: true)
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.expectNoMoreReads(["logs"])
    }

    @MainActor
    @Test func optingOutOfAccountReadsDuringWakeKeepsLocalRecovery() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.showCodexQuota()
        fixture.recovery.systemDidWake()
        fixture.codex.setAutomaticRefresh(false)
        try await fixture.expectNoMoreReads(["logs"])
    }

    @MainActor
    @Test func localRecoveryRequiresTheSelectedSourceAndCurrentDemand() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.codex.updateRefresh(\.logSeconds, to: 30)
        fixture.codex.setMenuInserted(.todayTokens, true)
        fixture.recovery.systemDidWake()
        fixture.providers.select(.cursor)
        fixture.providers.select(.codex)
        try await fixture.expectNoMoreReads([])
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.networkPathChanged(available: true)
        fixture.codex.setMenuInserted(.todayTokens, false)
        try await fixture.expectNoMoreReads([])
        fixture.recovery.systemDidWake()
        try await fixture.expectNoMoreReads([])
    }

    @MainActor
    @Test func cancellingWakeAccountReadPreservesTheActiveLocalScan() async throws {
        let account = GatedRefresh(())
        let logs = GatedRefresh(())
        let fixture = try RecoveryFixture(logGate: logs, accountGate: account)
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.showCodexQuota()
        fixture.recovery.systemDidWake()
        try await fixture.waitForReads(["quota", "account", "logs"])
        fixture.codex.setAutomaticRefresh(false)
        try await waitForRefresh { await account.cancellations == 1 }
        #expect(await logs.cancellations == 0)
        await account.release()
        await logs.release()
        try await waitForRefresh { !fixture.codex.checkingAccount && !fixture.codex.checkingLocal }
        #expect(fixture.codex.accountInfo == nil && fixture.codex.readings.logs != nil)
    }

    @MainActor
    @Test func localWakeRecoveryReusesAnExplicitReadDuringDebounce() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.codex.updateRefresh(\.logSeconds, to: 30)
        fixture.codex.setWorkspaceVisible(true)
        fixture.recovery.systemDidWake()
        await fixture.codex.refresh(.todayTokens)
        try await fixture.expectNoMoreReads(["logs"])
    }

    @MainActor
    @Test func localPauseStopsWakeAndReconnectScansWithoutBlockingAccountRecovery() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.recovery.systemWillSleep()
        fixture.codex.setAutomaticLocalRefresh(false)
        fixture.showCodexQuota()
        fixture.recovery.networkPathChanged(available: false)
        fixture.recovery.systemDidWake()
        fixture.recovery.networkPathChanged(available: true)
        try await fixture.waitForReads(["quota", "account"])
        try await fixture.expectNoMoreReads(["quota", "account"])
        fixture.codex.setAutomaticRefresh(false)
        fixture.codex.setAutomaticLocalRefresh(true)
        try await fixture.waitForReads(["quota", "account", "logs"])
    }

    @MainActor
    @Test func localPauseStopsBackgroundReadsAndStillAllowsOneExplicitLocalRefresh() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.close() }
        fixture.codex.updateRefresh(\.logSeconds, to: 30)
        fixture.codex.setAutomaticLocalRefresh(false)
        fixture.codex.setWorkspaceVisible(true)
        fixture.codex.setHUDVisible(true)
        fixture.codex.setProjectionVisible(true)
        fixture.codex.setMenuInserted(.tps, true)
        fixture.codex.setMenuInserted(.todayTokens, true)
        try await fixture.expectNoMoreReads([])
        await fixture.codex.refresh(.tps)
        try await fixture.expectNoMoreReads(["logs"])
        #expect(!fixture.codex.automaticRefresh && !fixture.codex.automaticLocalRefresh)
        fixture.recovery.systemWillSleep()
        fixture.codex.setAutomaticLocalRefresh(true)
        fixture.recovery.systemDidWake()
        try await fixture.waitForReads(["logs", "logs"])
        await fixture.codex.refreshScheduledLogs(screenLocked: true)
        try await fixture.expectNoMoreReads(["logs", "logs"])
        await fixture.codex.refreshScheduledLogs(screenLocked: false)
        try await fixture.waitForReads(["logs", "logs", "logs"])
    }

    @MainActor
    @Test func pausingLocalRefreshDiscardsALateBackgroundScan() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let gate = GatedRefresh(LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil,
                                             hasUnmeasurableResponse: false))
        let model = CodexMetricsModel(defaults: defaults, pollLogs: { await gate.read() })
        defer {
            model.systemWillSleep()
            defaults.removePersistentDomain(forName: suite)
            Task { await gate.release() }
        }
        model.setMenuInserted(.todayTokens, true)
        try await waitForRefresh { await gate.starts == 1 && model.checkingLocal }
        model.setAutomaticLocalRefresh(false)
        try await waitForRefresh { await gate.cancellations == 1 && !model.checkingLocal }
        await gate.release()
        try await waitForRefresh { await gate.returns == 1 }
        #expect(model.readings.logs == nil)
        await model.refreshLocal()
        #expect(model.readings.logs != nil)
        #expect(await gate.starts == 2)
    }

    @MainActor
    @Test func pausingLocalRefreshPreservesAnExplicitReadSharingTheSameScan() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let gate = GatedRefresh(LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil,
                                             hasUnmeasurableResponse: false))
        let model = CodexMetricsModel(defaults: defaults, pollLogs: { await gate.read() })
        defer {
            model.systemWillSleep()
            defaults.removePersistentDomain(forName: suite)
            Task { await gate.release() }
        }
        model.setWorkspaceVisible(true)
        try await waitForRefresh { await gate.starts == 1 }
        var requested = false
        let manual = Task { @MainActor in
            requested = true
            await model.refreshLocal()
        }
        try await waitForRefresh { requested }
        model.setAutomaticLocalRefresh(false)
        #expect(model.checkingLocal)
        await gate.release()
        await manual.value
        #expect(await gate.cancellations == 0)
        #expect(await gate.starts == 1)
        #expect(!model.checkingLocal && model.readings.logs != nil)
    }

    @MainActor
    @Test func turningOffAutomaticQuotaRefreshCancelsTheReadAndDiscardsALateResponse() async throws {
        let suite = "Naveway.CancelQuotaFixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let snapshot = QuotaSnapshot(fiveHour: nil, weekly: .init(usedPercent: 19, windowDurationMins: 10_080, resetsAt: nil),
                                     updatedAt: .now, source: .appServer)
        let gate = GatedRefresh(snapshot)
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in await gate.read() },
            pollLogs: { LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false) })
        defer {
            model.systemWillSleep()
            defaults.removePersistentDomain(forName: suite)
            Task { await gate.release() }
        }

        model.setMenuInserted(.weekly, true)
        model.setAutomaticRefresh(true)
        try await waitForRefresh { await gate.starts == 1 }
        model.setAutomaticRefresh(false)
        try await waitForRefresh { await gate.cancellations == 1 && !model.checkingQuota }
        await gate.release()
        try await waitForRefresh { await gate.returns == 1 }
        #expect(model.readings.displayQuota == nil)
        #expect(model.quotaError == nil)

        let manual = try await model.refreshQuota(codexHome: home)
        #expect(manual.weekly?.usedPercent == 19)
        #expect(model.readings.displayQuota?.weekly?.usedPercent == 19)
        #expect(await gate.starts == 2)
    }

    @MainActor
    @Test func disconnectingCursorKeepsItsExplicitReadWhenItSharesTheAutomaticRequest() async throws {
        let suite = "Naveway.CancelCursorFixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let snapshot = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: .now)
        let gate = GatedRefresh(ProviderUsageResult(provider: .cursor, status: .ready, snapshot: snapshot, message: ""))
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { _ in await gate.read() })
        defer {
            model.systemWillSleep()
            defaults.removePersistentDomain(forName: suite)
            Task { await gate.release() }
        }

        model.setInserted(.cursor, true)
        model.setAutoRefresh(.cursor, true)
        try await waitForRefresh { await gate.starts == 1 }
        var manualRequested = false
        let manual = Task { @MainActor in
            manualRequested = true
            await model.refresh(.cursor)
        }
        try await waitForRefresh { manualRequested }
        model.setNetworkAvailable(false)
        try await Task.sleep(for: .milliseconds(30))
        #expect(await gate.cancellations == 0)
        #expect(model.readiness[.cursor]?.status == .loading)

        await gate.release()
        await manual.value
        #expect(model.readiness[.cursor]?.status == .ready)
        #expect(await gate.starts == 1)
    }

    @MainActor
    @Test func cancellingBeforeTheReaderStartsDoesNotInvokeIt() async {
        let read = UsageRefreshRead<Int>()
        var calls = 0
        let consumer = Task {
            try await read.read(started: {
                withUnsafeCurrentTask { $0?.cancel() }
            }, operation: {
                calls += 1
                return 1
            })
        }

        await #expect(throws: CancellationError.self) { try await consumer.value }
        #expect(calls == 0)
        #expect(!read.isRunning)
    }

    @MainActor
    @Test func closingUsageBeforeCursorDispatchAllowsTheNextRecoveryRead() async throws {
        let suite = "Naveway.QueuedCursorFixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let reads = RecoveryReads()
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { provider in
            await reads.add(provider.rawValue)
            let snapshot = ProviderUsageSnapshot(provider: provider, scope: .accountPeriod, sampledAt: .now)
            return ProviderUsageResult(provider: provider, status: .ready, snapshot: snapshot, message: "")
        })
        defer {
            model.systemWillSleep()
            defaults.removePersistentDomain(forName: suite)
        }

        model.select(.cursor)
        model.setAutoRefresh(.cursor, true)
        let requestedAt = Date()
        withObservationTracking {
            _ = model.readiness[.cursor]
        } onChange: {
            MainActor.assumeIsolated { model.setWorkspaceVisible(false) }
        }
        model.setWorkspaceVisible(true)
        try await waitForRefresh { !model.permitsAutomaticRefresh(.cursor) && model.readiness[.cursor] == nil }
        #expect(await reads.values.isEmpty)

        model.setNetworkAvailable(false)
        model.setWorkspaceVisible(true)
        model.setNetworkAvailable(true)
        await model.refreshAfterRecovery(.cursor, requestedAt: requestedAt)
        #expect(await reads.values == ["cursor"])
        #expect(model.readiness[.cursor]?.status == .ready)
    }

    @MainActor
    @Test func initialNetworkBaselineDoesNotDelayTheNormalLaunchRead() async throws {
        let suite = "Naveway.LaunchReadFixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "metrics.provider.cursor.item")
        defaults.set(true, forKey: "metrics.provider.cursor.automatic")
        let reads = RecoveryReads()
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { provider in
            await reads.add(provider.rawValue)
            return ProviderUsageResult(provider: provider, status: .notFound, message: "")
        })
        defer { model.systemWillSleep() }

        model.setNetworkAvailable(true)
        model.start()

        try await waitForRefresh { await reads.values == ["cursor"] }
    }

    @MainActor
    @Test func switchingAwayCancelsACursorReadAlreadyStartedByWakeRecovery() async throws {
        let suite = "Naveway.CancelRecoveryFixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let snapshot = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: .now)
        let gate = GatedRefresh(ProviderUsageResult(provider: .cursor, status: .ready, snapshot: snapshot, message: ""))
        let providers = ProviderMetricsModel(defaults: defaults, readUsage: { _ in await gate.read() })
        let codex = CodexMetricsModel(home: FileManager.default.temporaryDirectory.appendingPathComponent(suite), defaults: defaults)
        let coordinator = UsageRefreshRecovery(codex: codex, providers: providers, debounce: .milliseconds(25))
        defer {
            coordinator.systemWillSleep()
            coordinator.stop()
            defaults.removePersistentDomain(forName: suite)
            Task { await gate.release() }
        }

        coordinator.systemWillSleep()
        providers.setInserted(.cursor, true)
        providers.setAutoRefresh(.cursor, true)
        providers.select(.cursor)
        coordinator.systemDidWake()
        try await waitForRefresh { await gate.starts == 1 }

        providers.select(.deepseekHarness)
        try await waitForRefresh { await gate.cancellations == 1 && providers.readiness[.cursor] == nil }
        await gate.release()
        try await waitForRefresh { await gate.returns == 1 }
        #expect(providers.readiness[.cursor] == nil)
    }

    @MainActor
    @Test func menuRefreshRemainsBusyWhenOnlyTheRequestedLogReadIsPending() async throws {
        let gate = GatedRefresh(())
        let fixture = try RecoveryFixture(logGate: gate)
        defer { fixture.close(); Task { await gate.release() } }
        let model = fixture.codex
        let refresh = Task { await model.refreshUsage() }
        defer { refresh.cancel() }
        try await waitForRefresh { model.checkingLocal && model.accountInfo != nil && model.readings.displayQuota != nil }
        #expect(!model.checkingQuota && !model.checkingAccount)
        #expect(fixture.busy(.metric(.weekly)))
        #expect(fixture.busy(.metric(.todayTokens)))
        #expect(!fixture.busy(.hardware(.cpu)))
        #expect(!fixture.busy(.provider(.cursor)))
        await gate.release()
        await refresh.value
        #expect(!fixture.busy(.metric(.weekly)))
    }

    @MainActor
    @Test func periodicLocalPollDoesNotDisableFullMenuRefreshAndSleepClearsProgress() async throws {
        let gate = GatedRefresh(())
        let fixture = try RecoveryFixture(logGate: gate)
        defer { fixture.close(); Task { await gate.release() } }
        let model = fixture.codex
        let poll = Task { await model.refreshLocal(automatic: true) }
        defer { poll.cancel() }
        try await waitForRefresh { await gate.starts == 1 }
        #expect(model.checkingLocal && !fixture.busy(.metric(.tps)))
        let requested = Task { await model.refreshUsage() }
        defer { requested.cancel() }
        try await waitForRefresh { model.refreshingUsage && model.accountInfo != nil }
        #expect(fixture.busy(.metric(.tps)))
        model.systemWillSleep()
        await requested.value
        await poll.value
        #expect(!model.checkingLocal && !fixture.busy(.metric(.tps)))
        await gate.release()
        try await waitForRefresh { await gate.returns == 1 }
        #expect(await gate.starts == 1)
        #expect(model.readings.logs == nil)
    }

    @MainActor
    @Test func otherDetailsRefreshBelongsOnlyToTheProviderBeingRead() async throws {
        let gate = GatedRefresh(())
        let fixture = try RecoveryFixture(providerGate: gate)
        defer { fixture.close(); Task { await gate.release() } }
        for source in [AssistantProvider.cursor, .deepseekHarness] {
            let refresh = Task { await fixture.providers.refresh(source) }
            try await waitForRefresh { fixture.busy(.provider(source)) }
            #expect(!fixture.busy(.provider(source == .cursor ? .deepseekHarness : .cursor)))
            #expect(!fixture.busy(.metric(.weekly)))
            #expect(!fixture.busy(.hardware(.network)))
            refresh.cancel()
            await refresh.value
            try await waitForRefresh { !fixture.busy(.provider(source)) }
            #expect(fixture.providers.readiness[source] == nil)
        }
    }

    @MainActor
    @Test func immediatelyReopeningDoesNotJoinACancelledRead() async throws {
        let read = UsageRefreshRead<Int>()
        let gate = GatedRefresh(1)
        let first = Task { try await read.read { await gate.read() } }
        defer { first.cancel(); Task { await gate.release() } }
        try await waitForRefresh { await gate.starts == 1 }
        let delayedReply = Task {
            try await Task.sleep(for: .milliseconds(150))
            await gate.release()
        }
        defer { delayedReply.cancel() }

        // Reopen on the same actor turn, before the queued cancellation callback runs.
        first.cancel()
        let value = try await read.read { 2 }
        #expect(value == 2)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(!read.isRunning)
    }

    @MainActor
    @Test func closingDetailsReleasesPendingReadsAndDiscardsLateResults() async throws {
        for destination in [MetricDestination.metric(.weekly), .provider(.cursor), .provider(.deepseekHarness)] {
            let gate = GatedRefresh(())
            let fixture = try RecoveryFixture(logGate: gate, providerGate: gate)
            defer { fixture.close(); Task { await gate.release() } }
            let panel = fixture.details(destination)
            try await Task.sleep(for: .milliseconds(120))
            try #require(panel.performCommand("r", keyCode: 15))
            try await waitForRefresh { await gate.starts == 1 }
            #expect(fixture.busy(destination))
            panel.close()
            try await waitForRefresh { await gate.cancellations == 1 && !fixture.busy(destination) }
            await gate.release()
            try await waitForRefresh { await gate.returns == 1 }
            #expect(fixture.codex.readings.logs == nil)
            #expect(fixture.providers.readiness.isEmpty)
        }
    }

    @MainActor
    @Test func closingDetailsPreservesAnotherConsumerOfTheSameRead() async throws {
        let gate = GatedRefresh(())
        let fixture = try RecoveryFixture(providerGate: gate)
        defer { fixture.close(); Task { await gate.release() } }
        let panel = fixture.details(.provider(.cursor))
        try await Task.sleep(for: .milliseconds(120))
        try #require(panel.performCommand("r", keyCode: 15))
        try await waitForRefresh { await gate.starts == 1 }
        var joined = false
        let workspace = Task {
            joined = true
            await fixture.providers.refresh(.cursor)
        }
        defer { workspace.cancel() }
        try await waitForRefresh { joined }
        panel.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await gate.starts == 1)
        #expect(await gate.cancellations == 0)
        #expect(fixture.busy(.provider(.cursor)))
        await gate.release()
        await workspace.value
        #expect(fixture.providers.readiness[.cursor]?.status == .ready)
        #expect(await gate.starts == 1)
    }

    @MainActor
    private func waitForRefresh(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition())
    }
}

private actor GatedRefresh<Value: Sendable> {
    private let value: Value
    private(set) var starts = 0
    private(set) var cancellations = 0
    private(set) var returns = 0
    private var released = false
    private var waiting: [CheckedContinuation<Value, Never>] = []

    init(_ value: Value) { self.value = value }

    func read() async -> Value {
        starts += 1
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if released { continuation.resume(returning: value) }
                else { waiting.append(continuation) }
            }
        } onCancel: {
            Task { await self.recordCancellation() }
        }
        returns += 1
        return result
    }

    func release() {
        released = true
        for waiter in waiting { waiter.resume(returning: value) }
        waiting.removeAll()
    }

    private func recordCancellation() { cancellations += 1 }
}

private actor RecoveryReads {
    private(set) var values: [String] = []
    func add(_ name: String) { values.append(name) }
}

@MainActor
private final class RecoveryFixture {
    let reads: RecoveryReads
    let codex: CodexMetricsModel
    let providers: ProviderMetricsModel
    let recovery: UsageRefreshRecovery
    private let suite: String
    private let defaults: UserDefaults

    func busy(_ destination: MetricDestination) -> Bool {
        destination.isRefreshing(codex: codex, providers: providers)
    }

    init(logGate: GatedRefresh<Void>? = nil, accountGate: GatedRefresh<Void>? = nil,
         providerGate: GatedRefresh<Void>? = nil) throws {
        let suite = "Naveway.RecoveryFixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let reads = RecoveryReads()
        self.suite = suite
        self.defaults = defaults
        self.reads = reads
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        codex = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            await reads.add("quota")
            return QuotaSnapshot(fiveHour: nil, weekly: .init(usedPercent: 38, windowDurationMins: 10_080, resetsAt: nil),
                                 updatedAt: .now, source: .appServer)
        }, readAccountInfo: { _ in
            await reads.add("account")
            await accountGate?.read()
            return AccountInfoSnapshot(planType: nil, summary: .init(lifetimeTokens: 500),
                                       dailyUsageBuckets: nil, updatedAt: .now)
        }, pollLogs: {
            await reads.add("logs")
            await logGate?.read()
            return LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false)
        })
        providers = ProviderMetricsModel(defaults: defaults, readUsage: { provider in
            await reads.add(provider.rawValue)
            await providerGate?.read()
            let scope: ProviderUsageScope = provider == .cursor ? .accountPeriod : .localSessions
            let sample = ProviderUsageSnapshot(provider: provider, scope: scope, sampledAt: .now)
            return ProviderUsageResult(provider: provider, status: .ready, snapshot: sample, message: "")
        })
        recovery = UsageRefreshRecovery(codex: codex, providers: providers, debounce: .milliseconds(25))
    }

    func details(_ destination: MetricDestination) -> DiagnosticPanel {
        defaults.set(false, forKey: MonitorDemand.enabledKey)
        let monitor = MonitorModel(defaults: defaults,
            deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
            thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }),
            clearPendingCPUAlert: {})
        let menu = MetricDetailsMenu(initial: destination, codex: codex, providers: providers, monitor: monitor,
                                     refreshWhenPresented: false, openMonitor: { _ in }, openSettings: {},
                                     openAbout: {}, openUsage: { _ in })
        return DiagnosticPanel(menu, width: 480, height: 440)
    }

    func showCodexQuota() {
        codex.updateRefresh(\.logSeconds, to: 30)
        codex.setMenuInserted(.weekly, true)
        codex.setAutomaticRefresh(true)
    }

    func showProvider(_ provider: AssistantProvider) {
        providers.setInserted(provider, true)
        providers.setAutoRefresh(provider, true)
    }

    func waitForReads(_ expected: [String]) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while await reads.values.count < expected.count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let calls = await reads.values
        #expect(calls.sorted() == expected.sorted())
    }

    func expectNoMoreReads(_ expected: [String]) async throws {
        // Wait for the requested work before checking for duplicate reads across the debounce window.
        if !expected.isEmpty { try await waitForReads(expected) }
        try await Task.sleep(for: .milliseconds(85))
        let calls = await reads.values
        #expect(calls.sorted() == expected.sorted())
    }

    func close() {
        recovery.systemWillSleep()
        recovery.stop()
        defaults.removePersistentDomain(forName: suite)
    }
}
