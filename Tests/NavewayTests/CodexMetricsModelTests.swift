import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct CodexMetricsModelTests {
    @Test func onlyLiveWindowDataChangesFiveHourAvailability() {
        let now = Date()
        let window = QuotaWindow(usedPercent: 38, windowDurationMins: 10_080, resetsAt: nil)
        var readings = CodexMetricReadings()
        readings.accept(QuotaSnapshot(fiveHour: nil, weekly: window, updatedAt: now, source: .logCache))
        #expect(readings.fiveHourAvailable == nil)

        readings.accept(QuotaSnapshot(fiveHour: nil, weekly: window, updatedAt: now, source: .appServer))
        #expect(readings.fiveHourAvailable == false)

        let credits = ResetCreditSummary(availableCount: 2, credits: nil)
        readings.accept(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer, resetCredits: credits))
        #expect(readings.fiveHourAvailable == false)
        #expect(readings.displayQuota?.weekly == window)
        #expect(readings.accountQuota?.resetCredits?.availableCount == 2)

        let cachedWithFiveHour = QuotaSnapshot(fiveHour: window, weekly: window, updatedAt: now.addingTimeInterval(60),
                                               source: .logCache)
        readings.logs = LogSnapshot(latestSample: nil, cachedQuota: cachedWithFiveHour, latestResponseAt: nil,
                                    hasUnmeasurableResponse: false)
        #expect(readings.displayQuota?.fiveHour == nil)
        #expect(readings.displayQuota?.weekly == window)
    }

    @Test func keepsLastValidResponseAndKeepsLocalTokensSeparate() {
        let ended = Date(timeIntervalSince1970: 2_000)
        let sample = TPSSample(id: "first", model: nil, outputTokens: 120, reasoningTokens: 0,
                               elapsedSeconds: 4, completedAt: ended)
        let invalid = TPSSample(id: "invalid", model: nil, outputTokens: 2, reasoningTokens: 0,
                                elapsedSeconds: 0, completedAt: ended.addingTimeInterval(1))
        var readings = CodexMetricReadings()
        var logs = LogSnapshot(latestSample: invalid, cachedQuota: nil, latestResponseAt: invalid.completedAt,
                               hasUnmeasurableResponse: true)
        logs.recentSamples = [sample, sample]
        readings.logs = logs
        #expect(readings.lastValidResponse == sample)
        #expect(readings.validResponses == [sample])
        #expect(readings.lastValidResponse?.tokensPerSecond == 30)
        #expect(readings.logs?.todayUsage == nil)
    }

    @MainActor
    @Test func overlappingQuotaConsumersShareAnAccountRead() async throws {
        actor QuotaFixture {
            var calls = 0
            var shouldFinish = false

            func read(_ home: URL) async throws -> QuotaSnapshot {
                calls += 1
                if calls == 1 {
                    let deadline = ContinuousClock.now + .seconds(5)
                    while !shouldFinish && ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    guard shouldFinish else { throw CocoaError(.userCancelled) }
                }
                return QuotaSnapshot(fiveHour: nil,
                                     weekly: QuotaWindow(usedPercent: 32, windowDurationMins: 10_080, resetsAt: nil),
                                     updatedAt: Date(timeIntervalSince1970: 1_000), source: .appServer)
            }

            func complete() { shouldFinish = true }
        }

        let fixture = QuotaFixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-quota-" + suite)
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { try await fixture.read($0) })
        let first = Task { try await model.refreshQuota(codexHome: home) }
        defer { first.cancel() }
        let startDeadline = ContinuousClock.now + .seconds(2)
        while await fixture.calls == 0, ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let startedCalls = await fixture.calls
        try #require(startedCalls == 1)

        var secondEntered = false
        let second = Task {
            secondEntered = true
            return try await model.refreshQuota(codexHome: home)
        }
        defer { second.cancel() }
        let secondDeadline = ContinuousClock.now + .seconds(2)
        while !secondEntered && ContinuousClock.now < secondDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(secondEntered)
        await fixture.complete()

        let firstQuota = try await first.value
        let secondQuota = try await second.value
        let calls = await fixture.calls
        #expect(calls == 1)
        #expect(firstQuota == secondQuota)
        #expect(model.readings.accountQuota == firstQuota)
    }

    @MainActor
    @Test func floatingHUDUsesLocalReadingsWithoutImplicitAccountPermission() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-hud-" + suite)
        let sample = TPSSample(id: "hud", model: nil, outputTokens: 120, reasoningTokens: 0,
                               elapsedSeconds: 4, completedAt: Date())
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            Issue.record("Showing the HUD must not implicitly authorize an account read.")
            throw CancellationError()
        }, pollLogs: {
            LogSnapshot(latestSample: sample, cachedQuota: nil, latestResponseAt: sample.completedAt,
                        hasUnmeasurableResponse: false)
        })
        model.setHUDVisible(true)
        defer { model.setHUDVisible(false) }
        await model.refreshLocal()
        model.setMenuInserted(.tps, true)
        defer { model.setMenuInserted(.tps, false) }

        #expect(model.readings.lastValidResponse == sample)
        #expect(model.item(.tps)?.tpsValue == "30")
        #expect(model.readings.displayQuota == nil)
    }

    @MainActor
    @Test func accountReadFailureDoesNotReplaceLastRealStatistics() async throws {
        enum ReadError: Error { case unavailable }
        actor AccountFixture {
            var requestedHomes: [URL] = []
            func read(_ home: URL) throws -> AccountInfoSnapshot {
                requestedHomes.append(home)
                guard requestedHomes.count == 1 else { throw ReadError.unavailable }
                return AccountInfoSnapshot(planType: "test", summary: AccountUsageSummary(lifetimeTokens: 123),
                                           updatedAt: Date(timeIntervalSince1970: 1_000))
            }
        }
        let fixture = AccountFixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-account-" + suite)
        let model = CodexMetricsModel(home: home, defaults: defaults, readAccountInfo: { try await fixture.read($0) },
                                      pollLogs: { LogSnapshot(latestSample: nil, cachedQuota: nil,
                                                              latestResponseAt: nil, hasUnmeasurableResponse: false) })
        #expect(!model.automaticRefresh)
        model.setWorkspaceVisible(true)
        let unsolicitedRequests = await fixture.requestedHomes
        #expect(unsolicitedRequests.isEmpty)
        model.setWorkspaceVisible(false)
        await model.refreshAccount()
        #expect(model.accountInfo?.summary?.lifetimeTokens == 123)
        #expect(model.accountInfo?.isStale == false)

        await model.refreshAccount()
        #expect(model.accountInfo?.summary?.lifetimeTokens == 123)
        #expect(model.accountInfo?.isStale == true)
        #expect(model.accountError != nil)
        let requestedHomes = await fixture.requestedHomes
        #expect(requestedHomes == Array(repeating: home.resolvingSymlinksInPath().standardizedFileURL, count: 2))
    }
}
