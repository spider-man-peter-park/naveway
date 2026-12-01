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
        logs.recentSamples = [sample]
        readings.logs = logs
        #expect(readings.lastValidResponse == sample)
        #expect(readings.lastValidResponse?.tokensPerSecond == 30)
        #expect(readings.logs?.todayUsage == nil)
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
