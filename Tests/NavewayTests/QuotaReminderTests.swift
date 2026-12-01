import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct QuotaReminderTests {
    @MainActor
    @Test func absentFiveHourWindowStaysDisabledWhenItReturns() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-window-" + suite)
        let reminders = QuotaReminders(home: home, defaults: defaults)
        #expect(reminders.options.fiveHourEnabled)
        reminders.applyWindowAvailability(false)
        #expect(!reminders.options.fiveHourEnabled)
        reminders.applyWindowAvailability(true)
        #expect(!reminders.options.fiveHourEnabled)
        let restored = QuotaReminders(home: home, defaults: defaults)
        #expect(!restored.options.fiveHourEnabled)
        #expect(restored.options.weeklyEnabled)
    }

    @MainActor
    @Test func revokedPermissionStopsBeforeTheAccountRequest() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-" + suite)
        let setup = QuotaReminders(home: home, defaults: defaults, isAuthorized: { false },
                                   requestAuthorization: { true }, readQuota: { _ in
            Issue.record("A denied worker must not contact Codex.")
            throw CancellationError()
        })
        await setup.update(\.lowQuotaEnabled, to: true)

        var permitted = true
        var requests: [URL] = []
        let reminders = QuotaReminders(home: home, defaults: defaults, isAuthorized: { permitted },
                                       readQuota: { requestedHome in
            requests.append(requestedHome)
            return QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .logCache)
        })
        let firstPoll = await reminders.pollOnce()
        #expect(firstPoll)
        permitted = false
        let revokedPoll = await reminders.pollOnce()
        #expect(!revokedPoll)
        #expect(requests == [home.resolvingSymlinksInPath().standardizedFileURL])
        #expect(reminders.message?.contains("System Settings") == true)
    }

    @MainActor
    @Test func optInIsScopedToTheCodexHome() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-" + suite)
        let homeA = root.appendingPathComponent("a")
        let homeB = root.appendingPathComponent("b")
        let first = QuotaReminders(home: homeA, defaults: defaults, isAuthorized: { false },
                                   requestAuthorization: { true })
        await first.update(\.lowQuotaEnabled, to: true)
        let reopenedFirst = QuotaReminders(home: homeA, defaults: defaults)
        let other = QuotaReminders(home: homeB, defaults: defaults, isAuthorized: { true }, readQuota: { _ in
            Issue.record("System permission alone does not opt a different Codex home in.")
            throw CancellationError()
        })

        #expect(reopenedFirst.options.lowQuotaEnabled)
        #expect(!other.options.anyEnabled)
        let otherPoll = await other.pollOnce()
        #expect(!otherPoll)
    }

    @Test func onlyFreshAccountReadingsWarnAndRecoveryIsDeduplicated() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        var engine = ReminderEngine(scope: "naveway.test")
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        options.recoveryEnabled = true
        let low = QuotaWindow(usedPercent: 93, windowDurationMins: 300, resetsAt: nil)
        let cached = QuotaSnapshot(fiveHour: low, weekly: nil, updatedAt: now, source: .logCache)
        #expect(engine.quotaRequests(cached, options: options, now: now).isEmpty)

        let live = QuotaSnapshot(fiveHour: low, weekly: nil, updatedAt: now, source: .appServer)
        let warning = try #require(engine.quotaRequests(live, options: options, now: now).first)
        #expect(warning.kind == .lowQuota)
        engine.acknowledge(warning, now: now)
        #expect(engine.quotaRequests(live, options: options, now: now).isEmpty)
        let recovered = QuotaSnapshot(fiveHour: QuotaWindow(usedPercent: 20, windowDurationMins: 300, resetsAt: nil),
                                      weekly: nil, updatedAt: now, source: .appServer)
        let recovery = try #require(engine.quotaRequests(recovered, options: options, now: now).first)
        #expect(recovery.kind == .recoveredQuota)
        engine.acknowledge(recovery, now: now)
        #expect(engine.quotaRequests(recovered, options: options, now: now).isEmpty)
    }

    @Test func resetCreditExpiryUsesReportedExpiryAndAcknowledgedIdentifiers() throws {
        let now = Date(timeIntervalSince1970: 50_000)
        let expiry = now.addingTimeInterval(4 * 86_400)
        let credit = ResetCredit(id: "one", resetType: "weekly", status: "available", expiresAt: expiry)
        let snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer,
                                     resetCredits: ResetCreditSummary(availableCount: 1, credits: [credit]))
        var engine = ReminderEngine(scope: "naveway.test")
        var options = ReminderOptions()
        options.creditExpiryEnabled = true
        options.creditLeadTime = .threeDays
        let request = try #require(engine.creditRequests(snapshot, options: options, now: now).first)
        #expect(request.kind == .creditExpiry)
        #expect(request.deliveryAt == now.addingTimeInterval(86_400))
        engine.acknowledge(request, now: now)
        let restored = ReminderEngine(state: engine.state, scope: "naveway.test")
        let later = now.addingTimeInterval(86_400)
        let fresh = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: later, source: .appServer,
                                  resetCredits: snapshot.resetCredits)
        #expect(restored.creditRequests(fresh, options: options, now: later).isEmpty)
    }
}
