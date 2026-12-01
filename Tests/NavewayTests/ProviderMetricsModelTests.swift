import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct ProviderMetricsModelTests {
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
