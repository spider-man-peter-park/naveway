import CodexMeterCore
import Foundation
import Testing
import UserNotifications
@testable import Naveway

struct QuotaReminderTests {
    @MainActor private final class DeliveryFixture {
        let domain = "NavewayTests.QuotaDelivery." + UUID().uuidString
        var requests: [UNNotificationRequest] = []
        var scheduled: [UNNotificationRequest] = []
        var removed: [String] = []
        var retracted: [String] = []
        var failing = false
        var permitted = true
        var onPermissionCheck: (() -> Void)?
        var onRead: (() -> Void)?
        var onPending: (() -> Void)?
        var now: Date?
        var onSubmit: ((UNNotificationRequest) -> Void)?
        var snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .logCache)
        var reads = 0

        func makeReminders(_ options: ReminderOptions) throws -> QuotaReminders {
            let defaults = try #require(UserDefaults(suiteName: domain))
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
            let path = home.resolvingSymlinksInPath().standardizedFileURL.path
            let scope = Data(path.utf8).base64EncodedString()
            defaults.set(try JSONEncoder().encode(options), forKey: "naveway.quota.options." + scope)
            let delivery = QuotaNotificationDelivery(pending: { self.onPending?(); return self.scheduled }, remove: { ids in
                self.removed += ids
                self.scheduled.removeAll { ids.contains($0.identifier) }
            }, submit: { request in
                self.requests.append(request)
                self.onSubmit?(request)
                if self.failing { throw CocoaError(.fileWriteUnknown) }
                if request.trigger != nil {
                    self.scheduled.removeAll { $0.identifier == request.identifier }
                    self.scheduled.append(request)
                }
            }, removeDelivered: { self.retracted += $0 })
            return QuotaReminders(home: home, defaults: defaults, delivery: delivery,
                                  currentDate: { self.now ?? Date() },
                                  isAuthorized: { self.onPermissionCheck?(); return self.permitted },
                                  requestAuthorization: { self.permitted },
                                  readQuota: { _ in self.reads += 1; self.onRead?(); return self.snapshot })
        }

        func cleanUp() { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }

    @MainActor @Test func showsAnInactiveWindowWithoutOptingInOrDisablingSeparateCreditAlerts() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.recoveryEnabled = true
        options.weeklyEnabled = false
        options.creditExpiryEnabled = true
        let reminders = try fixture.makeReminders(options)
        #expect(!reminders.needsWindow)
        reminders.applyWindowAvailability(false)
        #expect(reminders.needsWindow && reminders.options.anyEnabled)
        #expect(!reminders.options.weeklyEnabled && reminders.options.creditExpiryEnabled)
        reminders.applyWindowAvailability(true)
        #expect(reminders.needsWindow && !reminders.options.fiveHourEnabled)
        await reminders.update(\.creditExpiryEnabled, to: false)
        #expect(!reminders.options.anyEnabled && reminders.needsWindow)
        fixture.permitted = false
        await reminders.update(\.weeklyEnabled, to: true)
        #expect(reminders.notificationsBlocked && reminders.needsWindow)
        #expect(fixture.reads == 0 && fixture.requests.isEmpty)
    }

    @MainActor @Test func losingTheLastWindowDuringPermissionCheckAvoidsAnAccountRead() async throws {
        for creditAlerts in [false, true] {
            let fixture = DeliveryFixture()
            defer { fixture.cleanUp() }
            var options = ReminderOptions()
            options.lowQuotaEnabled = true
            options.weeklyEnabled = false
            options.creditExpiryEnabled = creditAlerts
            let reminders = try fixture.makeReminders(options)
            fixture.onPermissionCheck = { [weak reminders] in reminders?.applyWindowAvailability(false) }
            let keepPolling = await reminders.pollOnce()
            #expect(keepPolling == creditAlerts)
            #expect(fixture.reads == (creditAlerts ? 1 : 0))
            #expect(reminders.needsWindow && !reminders.options.fiveHourEnabled)
            #expect(fixture.requests.isEmpty)
        }
    }

    @MainActor @Test(arguments: [true, false])
    func cancellingBeforeOrDuringAuthorizationCannotEnableAlerts(cancelBefore: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        var requests = 0
        let reminders = QuotaReminders(home: home, defaults: defaults, isAuthorized: { false },
                                        requestAuthorization: {
            requests += 1
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        })
        let change = Task { @MainActor in
            if cancelBefore { withUnsafeCurrentTask { $0?.cancel() } }
            await reminders.update(\.lowQuotaEnabled, to: true)
        }
        await change.value
        #expect(requests == (cancelBefore ? 0 : 1))
        #expect(!reminders.options.anyEnabled && !reminders.changing)
        #expect(!QuotaReminders(home: home, defaults: defaults).options.anyEnabled)
    }

    @MainActor @Test func staleQuotaClearsAPreviousPermissionErrorAndFreshDeliveryRetriesOnce() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        let reminders = try fixture.makeReminders(options)
        fixture.permitted = false
        let blocked = await reminders.pollOnce()
        #expect(!blocked && reminders.notificationsBlocked && fixture.reads == 0)
        fixture.permitted = true
        let cached = await reminders.pollOnce()
        #expect(cached && !reminders.notificationsBlocked && reminders.message?.contains("Cached") == true)
        #expect(fixture.requests.isEmpty)
        let low = QuotaWindow(usedPercent: 94, windowDurationMins: 10080, resetsAt: nil)
        fixture.snapshot = QuotaSnapshot(fiveHour: nil, weekly: low, updatedAt: Date(), source: .appServer)
        fixture.failing = true
        _ = await reminders.pollOnce()
        #expect(reminders.message?.contains("retry") == true && reminders.fiveHourAvailable == false)
        fixture.failing = false
        _ = await reminders.pollOnce()
        _ = await reminders.pollOnce()
        #expect(reminders.message == nil && fixture.requests.count == 2)
        #expect(Set(fixture.requests.map(\.identifier)).count == 1)
    }

    @MainActor @Test(arguments: [301, -61])
    func waitingForPendingNotificationsCanInvalidateAReading(seconds: Int) async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        options.creditExpiryEnabled = true
        let reminders = try fixture.makeReminders(options)
        let now = Date()
        fixture.now = now
        let credit = ResetCredit(id: "keep", resetType: "weekly", status: "available",
                                 expiresAt: now.addingTimeInterval(4 * 86_400))
        fixture.snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer,
                                         resetCredits: ResetCreditSummary(availableCount: 1, credits: [credit]))
        #expect(await reminders.pollOnce())
        let scheduled = fixture.scheduled.map(\.identifier)
        #expect(scheduled.count == 2)
        let low = QuotaWindow(usedPercent: 95, windowDurationMins: 300, resetsAt: nil)
        fixture.snapshot = QuotaSnapshot(fiveHour: low, weekly: nil, updatedAt: now, source: .appServer,
                                         resetCredits: ResetCreditSummary(availableCount: 0, credits: []))
        fixture.onPending = { [weak fixture] in fixture?.now = now.addingTimeInterval(Double(seconds)) }
        #expect(await reminders.pollOnce())
        #expect(reminders.message?.contains("Cached") == true)
        #expect(fixture.removed.isEmpty && fixture.scheduled.map(\.identifier) == scheduled)
        #expect(fixture.requests.count == 2)
        fixture.onPending = nil
        fixture.now = now
        #expect(await reminders.pollOnce())
        #expect(reminders.message == nil && fixture.scheduled.isEmpty)
        #expect(fixture.requests.count == 3 && fixture.requests.last?.identifier.contains(".quota.fiveHour.") == true)
    }

    @MainActor @Test func stalledQuotaDeliveryDefersRemainingAlertsUntilAFreshRead() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        let reminders = try fixture.makeReminders(options)
        let now = Date()
        fixture.now = now
        let low = QuotaWindow(usedPercent: 97, windowDurationMins: 300, resetsAt: nil)
        let week = QuotaWindow(usedPercent: 92, windowDurationMins: 10080, resetsAt: nil)
        fixture.snapshot = QuotaSnapshot(fiveHour: low, weekly: week, updatedAt: now, source: .appServer)
        fixture.onSubmit = { [weak fixture] _ in fixture?.now = now.addingTimeInterval(301) }
        #expect(await reminders.pollOnce())
        #expect(fixture.requests.count == 1 && fixture.requests.first?.identifier.contains(".quota.fiveHour.") == true)
        #expect(reminders.message?.contains("Cached") == true)
        fixture.onSubmit = nil
        fixture.snapshot = QuotaSnapshot(fiveHour: low, weekly: week, updatedAt: now.addingTimeInterval(301), source: .appServer)
        #expect(await reminders.pollOnce())
        #expect(fixture.requests.count == 2 && fixture.requests.last?.identifier.contains(".quota.weekly.") == true)
        #expect(reminders.message == nil)
    }

    @MainActor @Test func aCreditExpiringDuringAnotherSubmissionIsSkippedWhileLaterCreditsStayScheduled() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.creditExpiryEnabled = true
        options.creditLeadTime = .oneDay
        let reminders = try fixture.makeReminders(options)
        let now = Date()
        fixture.now = now
        let cards = [30, 90, 172_800].map { seconds in
            ResetCredit(id: "card-\(seconds)", resetType: "weekly", status: "available",
                        expiresAt: now.addingTimeInterval(Double(seconds)))
        }
        fixture.snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer,
                                         resetCredits: ResetCreditSummary(availableCount: 3, credits: cards))
        fixture.onSubmit = { [weak fixture] _ in fixture?.now = now.addingTimeInterval(120) }
        #expect(await reminders.pollOnce())
        #expect(fixture.requests.count == 2)
        #expect(fixture.requests.first?.trigger == nil)
        let trigger = try #require(fixture.scheduled.first?.trigger as? UNTimeIntervalNotificationTrigger)
        #expect(trigger.timeInterval == 86_280)
        #expect(await reminders.pollOnce())
        #expect(fixture.requests.count == 2 && fixture.removed.isEmpty)
    }

    @MainActor @Test func replacesOnlyFutureCreditNoticesWithChangedContentAndPreservesOtherHomes() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.creditExpiryEnabled = true
        options.creditLeadTime = .oneDay
        let credit = ResetCredit(id: "test", resetType: "weekly", status: "available",
                                 expiresAt: Date().addingTimeInterval(4 * 86400))
        fixture.snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                         resetCredits: ResetCreditSummary(availableCount: 1, credits: [credit]))
        let reminders = try fixture.makeReminders(options)
        _ = await reminders.pollOnce()
        let initial = try #require(fixture.scheduled.first)
        let previous = UNMutableNotificationContent()
        previous.title = "Previous language"
        let otherID = "io.github.codexmeter.reminders.naveway.other.credit.other.1d"
        fixture.scheduled = [
            UNNotificationRequest(identifier: initial.identifier, content: previous, trigger: initial.trigger),
            UNNotificationRequest(identifier: otherID, content: previous, trigger: initial.trigger)
        ]
        _ = await reminders.pollOnce()
        _ = await reminders.pollOnce()
        #expect(fixture.requests.map(\.identifier) == [initial.identifier, initial.identifier])
        #expect(fixture.scheduled.last?.content.title == initial.content.title)
        #expect(fixture.removed.isEmpty && fixture.scheduled.count == 2)
        await reminders.update(\.creditExpiryEnabled, to: false)
        #expect(fixture.removed == [initial.identifier])
        #expect(fixture.scheduled.map(\.identifier) == [otherID])
    }

    @MainActor @Test func lateFiveHourReadCannotUndoTheRemovalWhileWeeklyRemainsEnabled() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        let reminders = try fixture.makeReminders(options)
        let low = QuotaWindow(usedPercent: 95, windowDurationMins: 300, resetsAt: nil)
        let week = QuotaWindow(usedPercent: 92, windowDurationMins: 10080, resetsAt: nil)
        fixture.snapshot = QuotaSnapshot(fiveHour: low, weekly: week, updatedAt: Date(), source: .appServer)
        reminders.applyWindowAvailability(true)
        fixture.onRead = { [weak reminders] in reminders?.applyWindowAvailability(false) }
        #expect(await reminders.pollOnce())
        #expect(reminders.fiveHourAvailable == false && !reminders.options.fiveHourEnabled)
        #expect(fixture.requests.count == 1 && fixture.requests.first?.identifier.contains(".quota.weekly.") == true)
        fixture.onRead = nil
        #expect(await reminders.pollOnce())
        #expect(reminders.fiveHourAvailable == true && !reminders.options.fiveHourEnabled)
        #expect(fixture.requests.count == 1)
    }

    @MainActor @Test func withdrawingAWindowWhileSubmittingLeavesTheWeeklyReminderAlone() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        let reminders = try fixture.makeReminders(options)
        fixture.snapshot = QuotaSnapshot(
            fiveHour: .init(usedPercent: 94, windowDurationMins: 300, resetsAt: nil),
            weekly: .init(usedPercent: 93, windowDurationMins: 10080, resetsAt: nil), updatedAt: Date(), source: .appServer)
        fixture.onSubmit = { [weak reminders] request in
            if request.identifier.contains(".quota.fiveHour.") {
                reminders?.applyWindowAvailability(false)
                reminders?.applyWindowAvailability(true)
            }
        }
        #expect(await reminders.pollOnce())
        let first = try #require(fixture.requests.first?.identifier)
        #expect(first.contains(".quota.fiveHour."))
        #expect(fixture.removed == [first] && fixture.retracted == [first])
        #expect(!reminders.options.fiveHourEnabled && reminders.options.weeklyEnabled)
        #expect(await reminders.pollOnce())
        #expect(fixture.requests.count == 2 && fixture.requests.last?.identifier.contains(".quota.weekly.") == true)
    }

    @MainActor @Test func failureAfterLosingTheLastWindowDoesNotShowARetryMessage() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        options.weeklyEnabled = false
        let reminders = try fixture.makeReminders(options)
        fixture.snapshot = QuotaSnapshot(fiveHour: .init(usedPercent: 95, windowDurationMins: 300, resetsAt: nil),
                                         weekly: nil, updatedAt: Date(), source: .appServer)
        fixture.failing = true
        fixture.onSubmit = { [weak reminders] _ in reminders?.applyWindowAvailability(false) }
        #expect(await !reminders.pollOnce())
        #expect(reminders.message == nil && reminders.needsWindow)
        #expect(fixture.requests.count == 1 && fixture.removed.isEmpty && fixture.retracted.isEmpty)
    }

    @MainActor @Test func partialCreditResponsesCannotEraseKnownFutureExpiries() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.creditExpiryEnabled = true
        options.creditLeadTime = .oneDay
        let reminders = try fixture.makeReminders(options)
        let first = ResetCredit(id: "one", resetType: "weekly", status: "available", expiresAt: Date().addingTimeInterval(4 * 86400))
        let next = ResetCredit(id: "two", resetType: "weekly", status: "available", expiresAt: Date().addingTimeInterval(8 * 86400))
        let missingDate = ResetCredit(id: "two", resetType: "weekly", status: "available")
        func refresh(_ count: Int, _ list: [ResetCredit]?) async {
            fixture.snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                             resetCredits: ResetCreditSummary(availableCount: count, credits: list))
            _ = await reminders.pollOnce()
        }
        await refresh(2, [first, next])
        let ids = fixture.scheduled.map(\.identifier)
        try #require(ids.count == 2)
        await refresh(2, nil)
        await refresh(2, [first])
        await refresh(2, [])
        await refresh(2, [first, missingDate])
        await refresh(2, [first, first])
        await refresh(0, [first])
        let used = ResetCredit(id: "one", resetType: "weekly", status: "used", expiresAt: first.expiresAt)
        await refresh(1, [first, used])
        await refresh(2, [first, next])
        #expect(fixture.removed.isEmpty && fixture.requests.count == 2)
        #expect(fixture.scheduled.map(\.identifier) == ids)
        await refresh(1, [next])
        #expect(fixture.removed == [ids[0]])
        #expect(fixture.scheduled.map(\.identifier) == [ids[1]])
        await refresh(0, nil)
        #expect(fixture.scheduled.isEmpty && fixture.removed == ids)
    }

    @MainActor @Test func aCreditOnlyReadingDoesNotDisarmLowQuotaRecoveryAcrossRelaunch() async throws {
        let fixture = DeliveryFixture()
        defer { fixture.cleanUp() }
        var options = ReminderOptions()
        options.lowQuotaEnabled = true
        options.recoveryEnabled = true
        options.creditExpiryEnabled = true
        options.creditLeadTime = .oneDay
        let low = QuotaWindow(usedPercent: 93, windowDurationMins: 300, resetsAt: nil)
        let recovered = QuotaWindow(usedPercent: 20, windowDurationMins: 300, resetsAt: nil)
        let credit = ResetCredit(id: "active", resetType: "weekly", status: "available",
                                 expiresAt: Date().addingTimeInterval(4 * 86400))
        let first = try fixture.makeReminders(options)
        fixture.snapshot = QuotaSnapshot(fiveHour: low, weekly: nil, updatedAt: Date(), source: .appServer)
        _ = await first.pollOnce()
        fixture.snapshot = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: Date(), source: .appServer,
                                         resetCredits: .init(availableCount: 1, credits: [credit]))
        _ = await first.pollOnce()
        #expect(first.fiveHourAvailable == true && fixture.scheduled.count == 1)
        let relaunched = try fixture.makeReminders(options)
        fixture.snapshot = QuotaSnapshot(fiveHour: recovered, weekly: nil, updatedAt: Date(), source: .appServer)
        _ = await relaunched.pollOnce()
        _ = await relaunched.pollOnce()
        let ids = fixture.requests.map(\.identifier)
        #expect(ids.count == 3)
        #expect(ids.filter { $0.contains(".low.") }.count == 1)
        #expect(ids.filter { $0.hasSuffix(".recovered") }.count == 1)
        #expect(fixture.scheduled.count == 1 && fixture.removed.isEmpty)
    }

    @MainActor @Test func coldLaunchDeliversAllDistinctUserActionsOnceInArrivalOrder() {
        let center = NavewayNotifications()
        let token = UUID()
        let creditID = ReminderEngine(scope: "naveway.fixture").creditPrefix + "test-credit.1d"
        let identifiers = [TrashReminders.identifier, AppRemovalNotification.identifier, creditID,
                           NavewayNotificationRoute.cpuIdentifier, CaptureFeedback.requestPrefix + token.uuidString]
        for id in identifiers {
            center.handleResponse(identifier: id, actionIdentifier: UNNotificationDefaultActionIdentifier)
            center.handleResponse(identifier: id, actionIdentifier: UNNotificationDismissActionIdentifier)
        }
        var received = [NavewayNotificationRoute]()
        center.setRouteHandler { received.append($0) }
        center.setRouteHandler { received.append($0) }
        #expect(received == [.trash, .appLeftovers(LeftoverReviewFilter()), .codexQuota,
                             .hardwareMonitor(.cpu), .captureRequest(token)])
        center.handleResponse(identifier: creditID, actionIdentifier: UNNotificationDefaultActionIdentifier)
        #expect(received.count == 6 && received.last == .codexQuota)
    }

    @MainActor
    @Test func defaultNotificationClicksRouteEvenBeforeWorkspaceSetup() {
        let notifications = NavewayNotifications()
        let scoped = ReminderEngine(scope: "naveway.\(Data("fixture-home".utf8).base64EncodedString())")
        let quotaID = scoped.prefix + "quota.weekly.cycle.low.10"
        let creditID = scoped.creditPrefix + "test-credit.1d"
        var routes: [NavewayNotificationRoute] = []

        notifications.handleResponse(identifier: quotaID, actionIdentifier: UNNotificationDefaultActionIdentifier)
        notifications.handleResponse(identifier: NavewayNotificationRoute.cpuIdentifier,
                                     actionIdentifier: UNNotificationDismissActionIdentifier)
        notifications.setRouteHandler { routes.append($0) }
        #expect(routes == [.codexQuota])

        notifications.setRouteHandler { routes.append($0) }
        notifications.handleResponse(identifier: creditID, actionIdentifier: UNNotificationDefaultActionIdentifier)
        notifications.handleResponse(identifier: NavewayNotificationRoute.cpuIdentifier,
                                     actionIdentifier: UNNotificationDefaultActionIdentifier)
        notifications.handleResponse(identifier: "naveway.device.\(UUID().uuidString)",
                                     actionIdentifier: UNNotificationDefaultActionIdentifier)
        notifications.handleResponse(identifier: "naveway.unrelated.alert", actionIdentifier: UNNotificationDefaultActionIdentifier)
        #expect(routes == [.codexQuota, .codexQuota, .hardwareMonitor(.cpu), .hardwareMonitor(nil)])
    }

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
