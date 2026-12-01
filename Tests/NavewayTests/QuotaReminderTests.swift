import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct QuotaReminderTests {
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
