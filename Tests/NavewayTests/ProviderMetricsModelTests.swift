import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct ProviderMetricsModelTests {
    @Test func usageTargetsFollowTheDisplayedMetricAndKeepHardwareSeparate() {
        for metric in [MenuBarMetric.fiveHour, .weekly] {
            let quota = MetricDestination(item: .codex(metric)).resolved(fiveHourAvailable: false)
            #expect(quota.usageTarget == UsageTarget(provider: .codex, section: .limits))
        }
        #expect(MetricDestination.metric(.tps).usageTarget == UsageTarget(provider: .codex, section: .responses))
        #expect(MetricDestination.metric(.todayTokens).usageTarget == UsageTarget(provider: .codex, section: .tokens))
        #expect(MetricDestination.hardware(.network).usageTarget == nil)
        #expect(MetricDestination.metric(.ram).usageTarget == nil)
        for source in [AssistantProvider.deepseekHarness, .cursor] {
            #expect(MetricDestination(source: source).usageTarget == UsageTarget(provider: source, section: .overview))
        }
    }

    @MainActor @Test func quotaNotificationOverridesAnOpenProviderSettingsPageWithoutEnablingReads() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProviderMetricsModel(defaults: defaults)
        model.select(.cursor)
        model.showUsageSection(.settings)
        model.openUsage(.quotaNotification)
        #expect(model.selected == .codex)
        #expect(model.workspaceSection == .limits)
        #expect(!model.autoRefresh(.cursor))
        #expect(!model.isInserted(.cursor))
        #expect(model.readiness.isEmpty)
    }

    @MainActor @Test func sourceSwitchPreservesOnlySettingsAndDoesNotPersistTheWorkspacePage() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProviderMetricsModel(defaults: defaults)
        model.setAutoRefresh(.deepseekHarness, false)
        model.showUsageSection(.responses)
        model.select(.codex)
        #expect(model.workspaceSection == .responses)
        model.select(.deepseekHarness)
        #expect(model.workspaceSection == .overview)
        model.showUsageSection(.limits)
        #expect(model.workspaceSection == .overview)
        model.showUsageSection(.settings)
        model.select(.cursor)
        #expect(model.workspaceSection == .settings)
        let reopened = ProviderMetricsModel(defaults: defaults)
        #expect(reopened.selected == .cursor)
        #expect(reopened.workspaceSection == .overview)
        #expect(!reopened.autoRefresh(.deepseekHarness))
    }

    @MainActor @Test func usageNavigationWorksWithMenuIndicatorsHiddenAndFollowsOtherDetails() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProviderMetricsModel(defaults: defaults)
        var session = MetricMenuSession()
        let initial = MetricDestination.metric(.weekly)
        _ = session.choose(.metric(.todayTokens), initial: initial)
        let target = try #require(session.selected?.usageTarget)
        model.openUsage(target)
        #expect(model.workspaceSection == .tokens)
        _ = session.choose(.provider(.cursor), initial: initial)
        let provider = try #require(session.selected?.usageTarget)
        model.openUsage(provider)
        #expect(model.selected == .cursor)
        #expect(model.workspaceSection == .overview)
        #expect(!model.isInserted(.cursor))
        #expect(UsageSection.choices(for: .cursor) == [.overview, .settings])
        #expect(UsageSection.choices(for: .codex) == [.overview, .limits, .tokens, .responses, .settings])
    }

    @Test func cursorAllowancePreservesSmallNonzeroAmountsAndRoundsOnce() {
        var input = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: .now)
        for locale in [Locale(identifier: "en"), Locale(identifier: "zh-Hans")] {
            for (percent, used, remaining) in [
                (0.0, "0.0%", "100.0%"), (0.0001, "<0.1%", ">99.9%"), (0.4, "0.4%", "99.6%"),
                (27.25, "27.3%", "72.7%"), (99.6, "99.6%", "0.4%"), (99.9999, ">99.9%", "<0.1%"),
                (100, "100.0%", "0.0%")
            ] {
                input.usedPercent = percent
                let value = CursorAllowance(input, locale: locale)
                #expect(value.used == used && value.remaining == remaining)
            }
            for invalid in [-1.0, 101, .infinity, .nan] {
                input.usedPercent = invalid
                input.costUSD = .nan
                input.limitUSD = -1
                let value = CursorAllowance(input, locale: locale)
                #expect(value.used == nil && value.remaining == nil && value.cost == nil && value.limit == nil)
            }
            input.usedPercent = nil
            input.costUSD = 0
            input.limitUSD = 50
            let money = CursorAllowance(input, locale: locale)
            #expect(money.cost?.hasSuffix("0.00") == true && money.limit?.hasSuffix("50.00") == true)
            #expect(money.used == nil && money.remaining == nil)
        }
    }

    @Test func providerPresentationRequiresMatchingSourceAndCurrentPeriod() {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let reset = start.addingTimeInterval(300)
        var input = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: start)
        input.periodStart = start
        input.resetAt = reset
        for status in [ProviderConnectionStatus.ready, .loading] {
            let report = ProviderUsageResult(provider: .cursor, status: status, snapshot: input, message: "")
            #expect(report.displaySnapshot(for: .cursor, at: start) == input)
            #expect(report.displaySnapshot(for: .cursor, at: start.addingTimeInterval(-1)) == nil)
            #expect(report.displaySnapshot(for: .cursor, at: reset) == nil)
            #expect(report.displaySnapshot(for: .deepseekHarness, at: start) == nil)
        }
        let failed = ProviderUsageResult(provider: .cursor, status: .unavailable, snapshot: input, message: "")
        #expect(failed.displaySnapshot(for: .cursor, at: start) == nil)
        for other in [ProviderUsageSnapshot(provider: .deepseekHarness, scope: .localSessions, sampledAt: start),
                      ProviderUsageSnapshot(provider: .cursor, scope: .localSessions, sampledAt: start)] {
            let report = ProviderUsageResult(provider: .cursor, status: .ready, snapshot: other, message: "")
            #expect(report.displaySnapshot(for: .cursor, at: start) == nil)
        }
    }

    @Test func automaticProviderReadsNeedBothOptInAndVisibility() {
        #expect(!ProviderRefreshPolicy(provider: .cursor, optedIn: false, visible: true).permitsRefresh)
        #expect(!ProviderRefreshPolicy(provider: .deepseekHarness, optedIn: true, visible: false).permitsRefresh)
        #expect(!ProviderRefreshPolicy(provider: .codex, optedIn: true, visible: true).permitsRefresh)
        #expect(ProviderRefreshPolicy(provider: .deepseekHarness, optedIn: true, visible: true).permitsRefresh)
    }

    @Test func checkpointRowsUseSourceTimeAndShowOnlyTheShortID() {
        let time = Date(timeIntervalSince1970: 123)
        let row = ProviderCheckpointRow(.init(id: "abcdefgh-rest-of-private-id", tokens: 7, updatedAt: time))
        #expect(row.label == "Session abcdefgh")
        #expect(row.updatedAt == time)
        #expect(row.tokens == 7)
        let missing = ProviderCheckpointRow(.init(id: "short"))
        #expect(missing.updatedAt == nil && missing.tokens == nil)
    }

    @MainActor
    @Test func alternativeMenusUseSeparateNativeMeasurements() async throws {
        actor Fixture {
            var providers: [AssistantProvider] = []
            func read(_ provider: AssistantProvider) -> ProviderUsageResult {
                providers.append(provider)
                let scope: ProviderUsageScope = provider == .cursor ? .accountPeriod : .localSessions
                var snapshot = ProviderUsageSnapshot(provider: provider, scope: scope, sampledAt: Date())
                if provider == .cursor { snapshot.usedPercent = 40 }
                else { snapshot.totalTokens = 2_000 }
                return ProviderUsageResult(provider: provider, status: .ready, snapshot: snapshot, message: "")
            }
        }
        let fixture = Fixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { await fixture.read($0) })
        model.setInserted(.cursor, true)
        model.select(.cursor)
        model.setWorkspaceVisible(true)
        defer {
            model.setWorkspaceVisible(false)
            model.setInserted(.cursor, false)
        }

        #expect(!model.autoRefresh(.cursor))
        let initial = await fixture.providers
        #expect(initial.isEmpty)

        await model.refresh(.cursor)
        await model.refresh(.deepseekHarness)
        let calls = await fixture.providers
        #expect(calls == [.cursor, .deepseekHarness])
        #expect(model.readiness[.cursor]?.snapshot?.scope == .accountPeriod)
        #expect(model.readiness[.deepseekHarness]?.snapshot?.scope == .localSessions)
        #expect(model.item(.cursor).title == "Cu 60%")
        #expect(model.item(.deepseekHarness).title.hasPrefix("DS "))
    }

    @MainActor
    @Test func cursorAllowanceExpiresAtItsReportedResetWithoutARefresh() async throws {
        actor Reader {
            private(set) var calls = 0
            var snapshot: ProviderUsageSnapshot?

            func read() -> ProviderUsageResult {
                calls += 1
                if snapshot == nil {
                    let now = Date()
                    var initial = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: now)
                    initial.usedPercent = 40
                    initial.periodLabel = "Weekly"
                    initial.resetAt = now.addingTimeInterval(1)
                    snapshot = initial
                }
                return .init(provider: .cursor, status: .ready, snapshot: snapshot, message: "")
            }
        }

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reader = Reader()
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { _ in await reader.read() })
        await model.refresh(.cursor)
        try #require(model.item(.cursor).title == "Cu 60%")

        let deadline = ContinuousClock.now + .seconds(3)
        while model.readiness[.cursor]?.snapshot != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.readiness[.cursor]?.status == .unavailable)
        #expect(model.item(.cursor).title == "Cu —")
        #expect(await reader.calls == 1)

        await model.refresh(.cursor)
        #expect(model.readiness[.cursor]?.snapshot == nil)
        #expect(model.item(.cursor).title == "Cu —")
        #expect(await reader.calls == 2)
    }

    @MainActor
    @Test func mismatchedProviderSnapshotsAreNotDisplayed() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { _ in
            let snapshot = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: Date())
            return ProviderUsageResult(provider: .deepseekHarness, status: .ready, snapshot: snapshot, message: "")
        })
        await model.refresh(.deepseekHarness)
        #expect(model.readiness[.deepseekHarness]?.status == .unsupported)
        #expect(model.readiness[.deepseekHarness]?.snapshot == nil)
        #expect(model.readiness[.cursor] == nil)
    }
}
