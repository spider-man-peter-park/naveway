import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct CodexMetricsModelTests {
    private actor LocalPolls {
        var count = 0
        func read() -> LogSnapshot {
            count += 1
            return LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false)
        }
    }

    @Test @MainActor func lockedDesktopLimitsScheduledLogWorkButKeepsTheFirstReadAndUnlock() async throws {
        let suite = "locked-logs-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let polls = LocalPolls()
        let model = CodexMetricsModel(defaults: defaults, pollLogs: { await polls.read() })
        await model.refreshScheduledLogs(screenLocked: true)
        let start = Date()
        for second in 1...59 {
            await model.refreshScheduledLogs(screenLocked: true, at: start.addingTimeInterval(Double(second)))
        }
        #expect(await polls.count == 1)
        await model.refreshScheduledLogs(screenLocked: true, at: start.addingTimeInterval(60))
        #expect(await polls.count == 2)
        await model.refreshScheduledLogs(screenLocked: false)
        #expect(await polls.count == 3)
    }

    @Test @MainActor func lockedLogScheduleHonorsManualReadsSleepAndClockChanges() async throws {
        let suite = "manual-logs-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let polls = LocalPolls()
        let model = CodexMetricsModel(defaults: defaults, pollLogs: { await polls.read() })
        await model.refresh(.todayTokens)
        await model.refreshScheduledLogs(screenLocked: true)
        #expect(await polls.count == 1)
        await model.refresh(.tps)
        #expect(await polls.count == 2)
        await model.refreshScheduledLogs(screenLocked: true, at: .distantPast)
        #expect(await polls.count == 3)
        model.systemWillSleep()
        await model.refreshScheduledLogs(screenLocked: false)
        await model.refreshScheduledLogs(screenLocked: true, at: .distantFuture)
        #expect(await polls.count == 3)
        #expect(!model.automaticRefresh)
    }

    @Test @MainActor func localRefreshChoiceIsPerHomeAndDoesNotChangeAccountConsent() async throws {
        let name = "local-refresh-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let polls = LocalPolls()
        let model = CodexMetricsModel(home: home, defaults: defaults, pollLogs: { await polls.read() })
        #expect(model.automaticLocalRefresh && !model.automaticRefresh)
        model.setAutomaticRefresh(true)
        model.setAutomaticLocalRefresh(false)
        let restored = CodexMetricsModel(home: home, defaults: defaults, pollLogs: { await polls.read() })
        #expect(!restored.automaticLocalRefresh && restored.automaticRefresh)
        restored.setAutomaticRefresh(false)
        await restored.refreshScheduledLogs(screenLocked: false)
        await restored.refreshScheduledLogs(screenLocked: true)
        #expect(await polls.count == 0)
        await restored.refreshLocal()
        #expect(await polls.count == 1)
        #expect(!restored.automaticLocalRefresh && !restored.checkingLocal)
        let other = CodexMetricsModel(home: home.appendingPathComponent("other"), defaults: defaults)
        #expect(other.automaticLocalRefresh && !other.automaticRefresh)
    }

    @Test func resetCardTitlesFollowTheSelectedLanguageAndPreserveCustomNames() {
        #expect(ResetCreditDisplay.title("Full reset", language: .simplifiedChinese) == "完整重置")
        #expect(ResetCreditDisplay.title(" full reset ", language: .english) == "Full reset")
        #expect(ResetCreditDisplay.title(nil, language: .simplifiedChinese) == "额度重置")
        #expect(ResetCreditDisplay.title("  ", language: .english) == "Quota reset")
        #expect(ResetCreditDisplay.title("Codex Pro", language: .simplifiedChinese) == "Codex Pro")
        #expect(ResetCreditDisplay.title("Settings…", language: .simplifiedChinese) == "Settings…")
    }

    @Test func historicalCardsDoNotHideMissingAvailableDetailsOrDetermineExpiry() {
        let now = Date(timeIntervalSince1970: 1000)
        let next = now.addingTimeInterval(80)
        let cards = [
            ResetCredit(id: "a", resetType: "full", status: "AVAILABLE", expiresAt: next),
            ResetCredit(id: "b", resetType: "weekly", status: "used", expiresAt: now.addingTimeInterval(5)),
            ResetCredit(id: "c", resetType: "full", status: "expired", expiresAt: now.addingTimeInterval(-1))
        ]
        let display = ResetCreditDisplay(.init(availableCount: 2, credits: cards), now: now, cached: false)
        #expect(display.details == .missing(1))
        #expect(display.earliestExpiry == next && !display.allExpiriesKnown)
        let zero = ResetCreditDisplay(.init(availableCount: 0, credits: cards), now: now, cached: false)
        #expect(zero.details == .inconsistent && zero.earliestExpiry == nil)
        let repeated = ResetCreditDisplay(.init(availableCount: 2, credits: [cards[0], cards[0]]), now: now, cached: false)
        #expect(repeated.details == .inconsistent && repeated.earliestExpiry == nil && !repeated.allExpiriesKnown)
        let spent = ResetCredit(id: "a", resetType: "full", status: "used", expiresAt: next)
        let conflicting = ResetCreditDisplay(.init(availableCount: 1, credits: [cards[0], spent]), now: now, cached: false)
        #expect(conflicting.details == .inconsistent && conflicting.earliestExpiry == nil && !conflicting.allExpiriesKnown)
    }

    @Test func creditCoverageDistinguishesNoListAnEmptyListAndAReportedZero() {
        let now = Date(timeIntervalSince1970: 1000)
        #expect(ResetCreditDisplay(.init(availableCount: 2), now: now, cached: false).details == .countOnly)
        #expect(ResetCreditDisplay(.init(availableCount: 2, credits: []), now: now, cached: false).details == .missing(2))
        #expect(ResetCreditDisplay(.init(availableCount: 0, credits: []), now: now, cached: false).details == .noneAvailable)
    }

    @Test func nextCreditExpiryRequiresALiveReadingAndAllDates() {
        let now = Date(timeIntervalSince1970: 1000)
        let first = now.addingTimeInterval(80)
        func display(_ second: Date?, cached: Bool = false) -> ResetCreditDisplay {
            let summary = ResetCreditSummary(availableCount: 2, credits: [
                .init(id: "a", resetType: "full", status: "available", expiresAt: first),
                .init(id: "b", resetType: "full", status: "available", expiresAt: second)
            ])
            return ResetCreditDisplay(summary, now: now, cached: cached)
        }
        let early = now.addingTimeInterval(60)
        #expect(display(early).earliestExpiry == early && display(early).allExpiriesKnown)
        #expect(display(early, cached: true).earliestExpiry == nil)
        #expect(display(nil).earliestExpiry == first && !display(nil).allExpiriesKnown)
        #expect(display(now).earliestExpiry == first && !display(now).allExpiriesKnown)
    }

    @Test func subscriptionNamesReflectOnlyTheReportedIdentifier() {
        #expect(CodexSubscriptionName(nil) == .unavailable)
        #expect(CodexSubscriptionName("  \n") == .unavailable)
        #expect(CodexSubscriptionName("unknown") == .unknown)
        #expect(CodexSubscriptionName("pro") == .reported("Pro"))
        #expect(CodexSubscriptionName("pro_lite") == .reported("Pro Lite"))
        #expect(CodexSubscriptionName("pro5x") == .reported("Pro 5×"))
        #expect(CodexSubscriptionName("pro10x") == .reported("Pro 10×"))
        #expect(CodexSubscriptionName("pro_trial") == .reported("pro_trial"))
        #expect(CodexSubscriptionName("selfServeBusinessProLite") == .reported("Business · Pro Lite"))
        #expect(CodexSubscriptionName(" \u{202E}new_tier\u{7} ") == .reported("new_tier"))
    }

    @Test func remainingQuotaBelowTheDisplayPrecisionIsDistinctFromZero() {
        let exhausted = QuotaWindow(usedPercent: 100, windowDurationMins: 10_080, resetsAt: nil)
        let low = QuotaWindow(usedPercent: 99.8, windowDurationMins: 10_080, resetsAt: nil)
        let ordinary = QuotaWindow(usedPercent: 20, windowDurationMins: 10_080, resetsAt: nil)
        #expect(exhausted.remainingPercentLabel == "0%")
        #expect(low.remainingPercentLabel == "<1%")
        #expect(QuotaWindow(usedPercent: 99.1, windowDurationMins: 300, resetsAt: nil).remainingPercentLabel == "<1%")
        #expect(QuotaWindow(usedPercent: 99, windowDurationMins: 300, resetsAt: nil).remainingPercentLabel == "1%")
        #expect(ordinary.remainingPercentLabel == "80%")
    }

    @Test @MainActor func quotaStatusUsesTheConfiguredCadenceAndTreatsClockReversalAsCached() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let date = Date().addingTimeInterval(-480)
        let snapshot = QuotaSnapshot(fiveHour: nil, weekly: .init(usedPercent: 15, windowDurationMins: 10_080, resetsAt: nil),
                                     updatedAt: date, source: .appServer, resetCredits: .init(availableCount: 1))
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in snapshot })
        #expect(model.quotaFocus().state == .unavailable && !model.quotaIsCached)
        model.updateRefresh(\.quotaSeconds, to: 600)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(model.quotaFocus().state == .paused && model.quotaIsCached && model.isQuotaCached(snapshot))
        model.setAutomaticRefresh(true)
        #expect(model.quotaFocus().state == .ready && !model.quotaIsCached && !model.isQuotaCached(snapshot))
        #expect(model.quotaFocus(at: date.addingTimeInterval(-1)).state == .cached)
        #expect(model.quotaFocus(at: date.addingTimeInterval(1200)).state == .ready)
        #expect(model.quotaFocus(at: date.addingTimeInterval(1201)).state == .cached)
        model.updateRefresh(\.quotaSeconds, to: 180)
        #expect(model.quotaIsCached && model.isQuotaCached(snapshot))
        #expect(model.readings.fiveHourAvailable == false)
    }

    @Test @MainActor func creditOnlyRepliesKeepLimitsCachedUntilAWindowIsConfirmed() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let date = Date()
        let five = QuotaWindow(usedPercent: 90, windowDurationMins: 300, resetsAt: date.addingTimeInterval(-1))
        let week = QuotaWindow(usedPercent: 90, windowDurationMins: 10_080, resetsAt: nil)
        let windows = QuotaSnapshot(fiveHour: five, weekly: week, updatedAt: date, source: .appServer)
        let credits = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: date, source: .appServer,
                                    resetCredits: .init(availableCount: 1))
        let exhausted = QuotaWindow(usedPercent: 100, windowDurationMins: 10_080, resetsAt: date)
        let final = QuotaSnapshot(fiveHour: five, weekly: exhausted, updatedAt: date, source: .appServer)
        let sequence = QuotaReads([.success(windows), .success(credits), .success(final), .failure(.unavailable), .success(windows)])
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await sequence.next() })
        model.setAutomaticRefresh(true)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(model.quotaFocus().limitingMetric == .fiveHour && model.quotaFocus().state == .low)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(model.quotaIsCached && model.readings.displayQuota?.fiveHour == five)
        #expect(model.readings.resetCreditSnapshot == credits && !model.isQuotaCached(credits))
        _ = try await model.refreshQuota(codexHome: home)
        #expect(model.quotaFocus().limitingMetric == .weekly && model.quotaFocus().state == .exhausted)
        await #expect(throws: QuotaReads.Failure.self) { _ = try await model.refreshQuota(codexHome: home) }
        #expect(model.quotaIsCached && model.quotaError != nil)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(!model.quotaIsCached && model.quotaError == nil && model.quotaFocus().state == .low)
    }

    @MainActor @Test func menuOnlyRefreshKeepsBothFiveHourControlsOffWhenThePlanReturns() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let five = QuotaWindow(usedPercent: 28, windowDurationMins: 300, resetsAt: nil)
        let week = QuotaWindow(usedPercent: 49, windowDurationMins: 10_080, resetsAt: nil)
        let reads = QuotaReads([
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .appServer)),
            .success(QuotaSnapshot(fiveHour: five, weekly: week, updatedAt: Date(), source: .appServer))
        ])
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await reads.next() })
        let reminders = model.reminders
        model.setMenuInserted(.fiveHour, true)
        model.setMenuInserted(.weekly, true)
        #expect(reminders.options.fiveHourEnabled && !reminders.options.anyEnabled)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(!model.menuInserted(.fiveHour) && model.menuInserted(.weekly))
        #expect(!reminders.options.fiveHourEnabled && reminders.fiveHourAvailable == false)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(!model.menuInserted(.fiveHour) && model.menuInserted(.weekly))
        #expect(reminders.fiveHourAvailable == true && !reminders.options.fiveHourEnabled)
        #expect(reminders.options.weeklyEnabled && !reminders.options.anyEnabled)
        #expect(!QuotaReminders(home: home, defaults: defaults).options.fiveHourEnabled)
    }

    @MainActor @Test func pendingAlertOptInCannotReenableARemovedAndRestoredWindow() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        var changed: (() -> Void)?
        let reminders = QuotaReminders(home: home, defaults: defaults, isAuthorized: { false },
                                       requestAuthorization: { changed?(); return true },
                                       readQuota: { _ in Issue.record("Unexpected quota poll"); throw CancellationError() })
        changed = { [weak reminders] in
            reminders?.applyWindowAvailability(false)
            reminders?.applyWindowAvailability(true)
        }
        await reminders.update(\.lowQuotaEnabled, to: true)
        #expect(reminders.options.lowQuotaEnabled && reminders.options.weeklyEnabled)
        #expect(!reminders.options.fiveHourEnabled && reminders.fiveHourAvailable == true)
        #expect(!QuotaReminders(home: home, defaults: defaults).options.fiveHourEnabled)
    }

    @MainActor @Test func restoringAWeeklyOnlyHomeRepairsBothStaleTogglesBeforeAnyRefresh() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let week = QuotaWindow(usedPercent: 55, windowDurationMins: 10_080, resetsAt: nil)
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .appServer)
        })
        model.setMenuInserted(.weekly, true)
        _ = try await model.refreshQuota(codexHome: home)
        let key = try #require(defaults.persistentDomain(forName: suite)?.keys.first { $0.hasSuffix(".display") })
        var oldDisplay = model.display
        oldDisplay.showFiveHour = true
        defaults.set(try JSONEncoder().encode(oldDisplay), forKey: key)
        let old = QuotaReminders(home: home, defaults: defaults)
        await old.update(\.fiveHourEnabled, to: true)
        #expect(old.options.fiveHourEnabled)

        let restored = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            Issue.record("Restoration must stay offline")
            throw CancellationError()
        })
        #expect(!restored.display.showFiveHour && restored.display.showWeekly)
        #expect(restored.reminders.fiveHourAvailable == false && !restored.reminders.options.fiveHourEnabled)
        restored.setMenuInserted(.fiveHour, true)
        restored.updateDisplay(\.showFiveHour, to: true)
        await restored.reminders.update(\.fiveHourEnabled, to: true)
        #expect(!restored.display.showFiveHour && !restored.reminders.options.fiveHourEnabled)
        let saved = try JSONDecoder().decode(DisplayOptions.self, from: #require(defaults.data(forKey: key)))
        #expect(!saved.showFiveHour && saved.showWeekly)
        #expect(!QuotaReminders(home: home, defaults: defaults).options.fiveHourEnabled)
    }

    @MainActor @Test func previousLiveLimitRestoresLegacyAvailabilityAfterACreditOnlyUpdate() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let week = QuotaWindow(usedPercent: 61, windowDurationMins: 10_080, resetsAt: nil)
        let reads = QuotaReads([
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .appServer)),
            .success(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                   resetCredits: .init(availableCount: 2)))
        ])
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await reads.next() })
        _ = try await model.refreshQuota(codexHome: home)
        _ = try await model.refreshQuota(codexHome: home)
        let key = try #require(defaults.persistentDomain(forName: suite)?.keys.first { $0.hasSuffix(".fiveHourAvailable") })
        defaults.removeObject(forKey: key)
        let restored = CodexMetricsModel(home: home, defaults: defaults)
        #expect(restored.readings.fiveHourAvailable == false && restored.reminders.fiveHourAvailable == false)
        #expect(defaults.object(forKey: key) as? Bool == false && restored.quotaIsCached)
        #expect(restored.readings.resetCreditSnapshot?.resetCredits?.availableCount == 2)
        #expect(restored.readings.displayQuota?.weekly == week)
    }

    @MainActor @Test func staleLogsErrorsAndCreditOnlyResponsesKeepAnUnknownPlanUnchanged() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let week = QuotaWindow(usedPercent: 8, windowDurationMins: 10_080, resetsAt: nil)
        let reads = QuotaReads([
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .appServer, isStale: true)),
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .logCache)),
            .success(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                   resetCredits: .init(availableCount: 0))),
            .failure(.unavailable)
        ])
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await reads.next() })
        model.setMenuInserted(.fiveHour, true)
        for _ in 0..<3 {
            _ = try await model.refreshQuota(codexHome: home)
            #expect(model.readings.fiveHourAvailable == nil && model.reminders.fiveHourAvailable == nil)
        }
        await #expect(throws: QuotaReads.Failure.self) { _ = try await model.refreshQuota(codexHome: home) }
        let restored = CodexMetricsModel(home: home, defaults: defaults)
        #expect(restored.readings.fiveHourAvailable == nil && restored.reminders.fiveHourAvailable == nil)
        #expect(restored.menuInserted(.fiveHour) && restored.reminders.options.fiveHourEnabled)
    }

    @MainActor @Test func creditUpdatesNeverPersistLogLimitsOverTheLastConfirmedWindows() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let five = QuotaWindow(usedPercent: 21, windowDurationMins: 300, resetsAt: nil)
        let week = QuotaWindow(usedPercent: 55, windowDurationMins: 10_080, resetsAt: nil)
        let log = QuotaWindow(usedPercent: 91, windowDurationMins: 10_080, resetsAt: nil)
        let reads = QuotaReads([
            .success(QuotaSnapshot(fiveHour: five, weekly: week, updatedAt: Date(), source: .appServer)),
            .success(QuotaSnapshot(fiveHour: nil, weekly: log, updatedAt: Date(), source: .logCache)),
            .success(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                   resetCredits: .init(availableCount: 2))),
            .success(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                   resetCredits: .init(availableCount: 1)))
        ])
        let first = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await reads.next() })
        for _ in 0..<3 { _ = try await first.refreshQuota(codexHome: home) }
        let second = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await reads.next() })
        _ = try await second.refreshQuota(codexHome: home)
        let third = CodexMetricsModel(home: home, defaults: defaults)
        #expect(third.readings.displayQuota?.fiveHour == five && third.readings.displayQuota?.weekly == week)
        #expect(third.readings.displayQuota?.isStale == true && third.reminders.fiveHourAvailable == true)
        #expect(third.readings.resetCreditSnapshot?.resetCredits?.availableCount == 1)
    }

    @MainActor @Test func explicitOptInAfterFiveHourRestorationIsIsolatedPerCodexHome() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let other = home.appendingPathComponent("other")
        let five = QuotaWindow(usedPercent: 33, windowDurationMins: 300, resetsAt: nil)
        let week = QuotaWindow(usedPercent: 45, windowDurationMins: 10_080, resetsAt: nil)
        let reads = QuotaReads([
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .appServer)),
            .success(QuotaSnapshot(fiveHour: five, weekly: week, updatedAt: Date(), source: .appServer))
        ])
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await reads.next() })
        _ = try await model.refreshQuota(codexHome: home)
        let untouched = CodexMetricsModel(home: other, defaults: defaults)
        #expect(untouched.reminders.options.fiveHourEnabled && untouched.reminders.fiveHourAvailable == nil)
        _ = try await model.refreshQuota(codexHome: home)
        #expect(!model.reminders.options.fiveHourEnabled)
        await model.reminders.update(\.fiveHourEnabled, to: true)
        model.setMenuInserted(.fiveHour, true)
        let restored = CodexMetricsModel(home: home, defaults: defaults)
        #expect(restored.reminders.options.fiveHourEnabled && restored.menuInserted(.fiveHour))
        #expect(restored.reminders.fiveHourAvailable == true && !restored.reminders.options.anyEnabled)
        #expect(!untouched.menuInserted(.fiveHour))
    }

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

    @MainActor
    @Test func cachedCreditDetailsKeepDuplicateWarningsWithoutStoringServerIdentifiers() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let now = Date()
        let first = ResetCredit(id: "server-card-one", resetType: "full", status: "available",
                                expiresAt: now.addingTimeInterval(90_000), description: "private-field")
        let next = ResetCredit(id: "server-card-two", resetType: "full", status: "available",
                               expiresAt: first.expiresAt)
        let used = ResetCredit(id: first.id, resetType: "full", status: "used")
        let readings = QuotaReads([[first, next, used], [first, next]].map { cards in
            .success(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer,
                                   resetCredits: .init(availableCount: 2, credits: cards)))
        })
        let live = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await readings.next() })
        for expected in [ResetCreditDisplay.Details.inconsistent, .complete] {
            _ = try await live.refreshQuota(codexHome: home)
            let current = try #require(live.readings.resetCreditSnapshot?.resetCredits)
            #expect(ResetCreditDisplay(current, now: now, cached: false).details == expected)
            let restored = cacheOnlyModel(home: home, defaults: defaults)
            let cached = try #require(restored.readings.resetCreditSnapshot?.resetCredits)
            let display = ResetCreditDisplay(cached, now: now, cached: true)
            #expect(display.details == expected)
            #expect(display.earliestExpiry == nil)
            let cards = try #require(cached.credits)
            #expect(Set(cards.map(\.id)).count == 2)
            #expect(cards.map(\.status) == current.credits?.map(\.status))
            #expect(cards.allSatisfy { $0.description == nil && $0.id != first.id && $0.id != next.id })
        }
    }

    @MainActor
    @Test func savedSnapshotsRestoreTheirSeparateDatesAndNeverReadAnotherHome() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let home = directory.appendingPathComponent("home", isDirectory: true)
        let alias = directory.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home)

        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)
        let week = QuotaWindow(usedPercent: 32, windowDurationMins: 10_080, resetsAt: second)
        let card = ResetCredit(id: "private-fixture-card-id", resetType: "weekly", status: "available",
                               grantedAt: first, expiresAt: second, title: "Fixture reset",
                               description: "private-fixture-description")
        let readings = QuotaReads([
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: first, source: .appServer)),
            .success(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: second, source: .appServer,
                                   resetCredits: ResetCreditSummary(availableCount: 3, credits: [card])))
        ])
        let days = [AccountDailyUsageBucket(startDate: "2026-09-01", tokens: 0),
                    AccountDailyUsageBucket(startDate: "2026-08-29", tokens: 24_500),
                    AccountDailyUsageBucket(startDate: "2026-08-20", tokens: 99)]
        let accountRead = Date(timeIntervalSince1970: 3_000)
        let account = AccountInfoSnapshot(planType: "pro5x", summary: .init(lifetimeTokens: 24_599),
                                          dailyUsageBuckets: days, updatedAt: accountRead)
        let live = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await readings.next() },
                                     readAccountInfo: { _ in account })
        _ = try await live.refreshQuota(codexHome: home)
        _ = try await live.refreshQuota(codexHome: home)
        await live.refreshAccount()

        let restored = cacheOnlyModel(home: alias, defaults: defaults)
        #expect(restored.readings.fiveHourAvailable == false)
        #expect(restored.readings.displayQuota?.weekly == week)
        #expect(restored.readings.displayQuota?.updatedAt == first)
        #expect(restored.quotaIsCached)
        let credits = try #require(restored.readings.resetCreditSnapshot)
        #expect(credits.updatedAt == second && restored.isQuotaCached(credits))
        #expect(credits.resetCredits?.availableCount == 3)
        let restoredCard = try #require(credits.resetCredits?.credits?.first)
        #expect(restoredCard.title == card.title && restoredCard.status == card.status)
        #expect(restoredCard.grantedAt == first && restoredCard.expiresAt == second)
        #expect(restoredCard.id != card.id && restoredCard.description == nil)
        #expect(restored.accountInfo?.isStale == true && restored.accountInfo?.updatedAt == accountRead)
        #expect(CodexSubscriptionName(restored.accountInfo?.planType) == .reported("Pro 5×"))
        #expect(restored.accountInfo?.dailyUsageBuckets == days)
        let chart = try #require(restored.accountInfo?.dailyUsageBuckets.flatMap { TokenUsageSeries(buckets: $0) })
        #expect(chart.startDay == "2026-08-26" && chart.endDay == "2026-09-01")
        #expect(chart.days.first { $0.day == "2026-09-01" }?.tokens == 0)
        #expect(chart.days.first { $0.day == "2026-08-31" }?.tokens == nil)
        #expect(chart.days.first { $0.day == "2026-08-29" }?.segment != chart.days.last?.segment)

        let unrelated = cacheOnlyModel(home: directory.appendingPathComponent("other-home"), defaults: defaults)
        #expect(unrelated.accountInfo == nil && unrelated.readings.displayQuota == nil)
        #expect(unrelated.readings.resetCreditSnapshot == nil)
    }

    @MainActor
    @Test func aRejectedReadKeepsTheCountAndLaterOmissionReplacesZeroWithUnknown() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let week = QuotaWindow(usedPercent: 22, windowDurationMins: 10_080, resetsAt: nil)
        let first = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        let sequence = QuotaReads([
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: first, source: .appServer,
                                   resetCredits: .init(availableCount: 0, credits: []))),
            .failure(.unavailable),
            .success(QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: later, source: .appServer))
        ])
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in try await sequence.next() })
        _ = try await model.refreshQuota(codexHome: home)
        await #expect(throws: QuotaReads.Failure.self) { _ = try await model.refreshQuota(codexHome: home) }
        let savedZero = cacheOnlyModel(home: home, defaults: defaults)
        #expect(savedZero.readings.resetCreditSnapshot?.resetCredits?.availableCount == 0)
        #expect(savedZero.readings.resetCreditSnapshot?.updatedAt == first)

        _ = try await model.refreshQuota(codexHome: home)
        let savedUnknown = cacheOnlyModel(home: home, defaults: defaults)
        #expect(savedUnknown.readings.resetCreditSnapshot?.resetCredits == nil)
        #expect(savedUnknown.readings.resetCreditSnapshot?.updatedAt == later)
        #expect(savedUnknown.readings.displayQuota?.weekly == week)
    }

    @MainActor private func cacheOnlyModel(home: URL, defaults: UserDefaults) -> CodexMetricsModel {
        CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            Issue.record("Restoring a saved snapshot must not read an account.")
            throw QuotaReads.Failure.unavailable
        }, readAccountInfo: { _ in
            Issue.record("Restoring a saved snapshot must not request historical account data.")
            throw QuotaReads.Failure.unavailable
        })
    }

    private actor QuotaReads {
        enum Failure: Error { case unavailable }
        private var values: [Result<QuotaSnapshot, Failure>]

        init(_ values: [Result<QuotaSnapshot, Failure>]) { self.values = values }

        func next() throws -> QuotaSnapshot {
            guard !values.isEmpty else { throw Failure.unavailable }
            return try values.removeFirst().get()
        }
    }
}
