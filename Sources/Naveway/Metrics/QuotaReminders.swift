import CodexMeterCore
import SwiftUI
import UserNotifications

enum NavewayNotificationRoute: Equatable, Sendable {
    case codexQuota, hardwareMonitor(MonitorReadout?), trash, capture, windowSet, captureRequest(UUID)
    case screenshot(ScreenshotNotification)
    case appLeftovers(LeftoverReviewFilter)

    static let cpuIdentifier = "naveway.cpu"
    private static let devicePrefix = "naveway.device."
    private static let codexPrefix = ReminderEngine(scope: "naveway").prefix

    init?(identifier: String, removedApps: [String] = [], screenshot: ScreenshotNotification? = nil) {
        if identifier == TrashReminders.identifier {
            self = .trash
            return
        }
        if identifier == AppRemovalNotification.identifier {
            let filter = LeftoverReviewFilter(removedApps)
            guard removedApps.isEmpty || !filter.bundleIDs.isEmpty else { return nil }
            self = .appLeftovers(filter)
            return
        }
        if identifier == CaptureFeedback.screenshotIdentifier {
            self = screenshot.map(Self.screenshot) ?? .capture
            return
        }
        if identifier == CaptureFeedback.windowSetIdentifier {
            self = .windowSet
            return
        }
        if identifier.hasPrefix(CaptureFeedback.requestPrefix),
           let token = UUID(uuidString: String(identifier.dropFirst(CaptureFeedback.requestPrefix.count))) {
            self = .captureRequest(token)
            return
        }
        if identifier == Self.cpuIdentifier {
            self = .hardwareMonitor(.cpu)
            return
        }
        if identifier.hasPrefix(Self.devicePrefix),
           UUID(uuidString: String(identifier.dropFirst(Self.devicePrefix.count))) != nil {
            self = .hardwareMonitor(nil)
            return
        }
        guard identifier.hasPrefix(Self.codexPrefix) else { return nil }
        let parts = identifier.dropFirst(Self.codexPrefix.count)
            .split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[2].isEmpty,
              parts[1] == "quota" || parts[1] == "credit" else { return nil }
        self = .codexQuota
    }
}

final class NavewayNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NavewayNotifications()
    @MainActor private var routeHandler: (@MainActor (NavewayNotificationRoute) -> Void)?
    @MainActor private var pendingRoutes: [NavewayNotificationRoute] = []

    @MainActor
    func start() {
        UNUserNotificationCenter.current().delegate = self
    }

    @MainActor
    func setRouteHandler(_ handler: @escaping @MainActor (NavewayNotificationRoute) -> Void) {
        routeHandler = handler
        // More than one notification can be opened while the workspace starts.
        // Remove the pending actions first so installing the handler again is safe.
        let waiting = pendingRoutes
        pendingRoutes.removeAll()
        for route in waiting { handler(route) }
    }

    @MainActor
    func handleResponse(identifier: String, actionIdentifier: String, removedApps: [String] = [], screenshot: ScreenshotNotification? = nil) {
        guard actionIdentifier == UNNotificationDefaultActionIdentifier,
              let route = NavewayNotificationRoute(identifier: identifier, removedApps: removedApps, screenshot: screenshot) else { return }
        if let routeHandler { routeHandler(route) }
        else { pendingRoutes.append(route) }
    }

    @MainActor
    func isAuthorized() async -> Bool {
        start()
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    @MainActor
    func authorize() async throws -> Bool {
        start()
        return try await NavewayPermission.notifications.state.authorizeNotifications()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        switch NavewayNotificationRoute(identifier: notification.request.identifier) {
        case .capture, .screenshot, .windowSet, .captureRequest: [.banner, .list]
        default: [.banner, .list, .sound]
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let identifier = response.notification.request.identifier
        let actionIdentifier = response.actionIdentifier
        let removedApps = AppRemovalNotification.identifiers(in: response.notification.request.content)
        let screenshot = ScreenshotNotification.parse(response.notification.request.content.userInfo)
        await handleResponse(identifier: identifier, actionIdentifier: actionIdentifier,
                             removedApps: removedApps, screenshot: screenshot)
    }
}

struct QuotaNotificationDelivery {
    var pending: @MainActor () async -> [UNNotificationRequest]
    var remove: @MainActor ([String]) -> Void
    var submit: @MainActor (UNNotificationRequest) async throws -> Void
    var removeDelivered: @MainActor ([String]) -> Void = { _ in }

    static let system = Self(
        pending: { await UNUserNotificationCenter.current().pendingNotificationRequests() },
        remove: { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: $0) },
        submit: { try await UNUserNotificationCenter.current().add($0) },
        removeDelivered: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0) }
    )
}

@MainActor
@Observable
final class QuotaReminders {
    private(set) var options: ReminderOptions
    private(set) var message: String?
    private(set) var changing = false
    private var engine: ReminderEngine
    private(set) var fiveHourAvailable: Bool?
    @ObservationIgnored private var windowRemovalRevision = 0
    private let delivery: QuotaNotificationDelivery

    var needsWindow: Bool {
        (options.lowQuotaEnabled || options.recoveryEnabled) && !options.quotaEnabled
    }
    @ObservationIgnored private var worker: Task<Void, Never>?
    private let optionsKey: String
    private let stateKey: String
    private let home: URL
    private let defaults: UserDefaults
    private let currentDate: @MainActor () -> Date
    private let isAuthorized: @MainActor () async -> Bool
    private let requestAuthorization: @MainActor () async throws -> Bool
    private let readQuota: @MainActor (URL) async throws -> QuotaSnapshot
    private static let permissionMessage = "Allow notifications for Naveway in System Settings."
    var notificationsBlocked: Bool { message == Self.permissionMessage }

    init(home: URL = CodexUsageSections.codexHome,
         defaults: UserDefaults = .standard,
         delivery: QuotaNotificationDelivery = .system,
         currentDate: @escaping @MainActor () -> Date = { Date() },
         isAuthorized: @escaping @MainActor () async -> Bool = {
             await NavewayNotifications.shared.isAuthorized()
         },
         requestAuthorization: @escaping @MainActor () async throws -> Bool = {
             try await NavewayNotifications.shared.authorize()
         },
         readQuota: @escaping @MainActor (URL) async throws -> QuotaSnapshot = {
             try await CodexMetricsModel.shared.refreshQuota(codexHome: $0)
         }) {
        let normalizedHome = home.resolvingSymlinksInPath().standardizedFileURL
        self.home = normalizedHome
        self.defaults = defaults
        self.delivery = delivery
        self.currentDate = currentDate
        self.isAuthorized = isAuthorized
        self.requestAuthorization = requestAuthorization
        self.readQuota = readQuota
        let scope = Data(normalizedHome.path.utf8).base64EncodedString()
        optionsKey = "naveway.quota.options." + scope
        stateKey = "naveway.quota.state." + scope
        options = defaults.data(forKey: optionsKey)
            .flatMap { try? JSONDecoder().decode(ReminderOptions.self, from: $0) } ?? ReminderOptions()
        let state = defaults.data(forKey: stateKey)
            .flatMap { try? JSONDecoder().decode(ReminderState.self, from: $0) } ?? ReminderState()
        engine = ReminderEngine(state: state, scope: "naveway." + scope)
    }

    deinit { worker?.cancel() }

    func update<Value>(_ keyPath: WritableKeyPath<ReminderOptions, Value>, to value: Value) async {
        guard !changing, !Task.isCancelled else { return }
        let removalRevision = windowRemovalRevision
        var next = options
        next[keyPath: keyPath] = value
        if fiveHourAvailable == false { next.fiveHourEnabled = false }
        changing = true
        defer {
            changing = false
            start()
        }
        do {
            if next.anyEnabled, !options.anyEnabled {
                let approved = try await requestAuthorization()
                guard !Task.isCancelled else { return }
                guard approved else {
                    message = Self.permissionMessage
                    return
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = "Couldn’t check Codex notification access. Try again."
            return
        }
        worker?.cancel()
        let previous = worker
        worker = nil
        await previous?.value
        guard !Task.isCancelled else { return }
        // A window can disappear and return while macOS is waiting for notification consent.
        if windowRemovalRevision != removalRevision { next.fiveHourEnabled = false }
        if options.recoveryEnabled && !next.recoveryEnabled { engine.resetRecoveryTracking() }
        let removingCredits = options.creditExpiryEnabled
            && (!next.creditExpiryEnabled || options.creditLeadTime != next.creditLeadTime)
        options = next
        persistOptions()
        persistState()
        if removingCredits {
            let pending = await delivery.pending()
            let obsolete = pending.map(\.identifier).filter { $0.hasPrefix(engine.creditPrefix) }
            if !obsolete.isEmpty { delivery.remove(obsolete) }
        }
        message = nil
    }

    func start() {
        guard worker == nil, !changing, options.anyEnabled else { return }
        worker = Task { [weak self] in
            defer { self?.worker = nil }
            while !Task.isCancelled, await self?.pollOnce() == true {
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    func applyWindowAvailability(_ available: Bool?) {
        guard let available, available != fiveHourAvailable else { return }
        fiveHourAvailable = available
        guard !available else { return }
        windowRemovalRevision += 1
        guard options.fiveHourEnabled else { return }
        options.fiveHourEnabled = false
        persistOptions()
        if !options.anyEnabled { worker?.cancel() }
    }

    @discardableResult
    func pollOnce() async -> Bool {
        guard options.anyEnabled, !Task.isCancelled else { return false }
        let permitted = await isAuthorized()
        // Another quota refresh can remove the last active window while access is checked.
        guard !Task.isCancelled, options.anyEnabled else { return false }
        guard permitted else {
            message = Self.permissionMessage
            return false
        }

        do {
            let initialAvailability = fiveHourAvailable
            let removalRevision = windowRemovalRevision
            let snapshot = try await readQuota(home)
            guard !Task.isCancelled, options.anyEnabled else { return false }
            guard freshDate(for: snapshot) != nil else { return true }
            message = nil
            // The shared account reader can reconcile a newer window set
            // before this suspended continuation gets to process its result.
            if initialAvailability == fiveHourAvailable, removalRevision == windowRemovalRevision,
               snapshot.fiveHour != nil || snapshot.weekly != nil {
                applyWindowAvailability(snapshot.fiveHour != nil)
            }
            guard options.anyEnabled else { return false }
            return await deliver(snapshot)
        } catch {
            guard !Task.isCancelled, options.anyEnabled else { return false }
            message = "Codex quota could not be checked using the current sign-in."
            return true
        }
    }

    private func freshDate(for snapshot: QuotaSnapshot) -> Date? {
        let now = currentDate()
        guard ReminderEngine.isFresh(snapshot, now: now) else {
            message = "Waiting for fresh Codex account data. Cached readings do not trigger alerts."
            return nil
        }
        return now
    }

    private func deliver(_ snapshot: QuotaSnapshot) async -> Bool {
        let permitted = await isAuthorized()
        guard !Task.isCancelled, options.anyEnabled else { return false }
        guard permitted else {
            message = Self.permissionMessage
            return false
        }
        let pending = await delivery.pending()
        guard !Task.isCancelled, options.anyEnabled else { return false }
        // The Mac may have slept while Notification Center was answering.
        // Never withdraw or schedule a reminder from a now-stale reading.
        guard let now = freshDate(for: snapshot) else { return true }
        let scheduled = Dictionary(pending.map { ($0.identifier, $0.content) }, uniquingKeysWith: { first, _ in first })
        let pendingIDs = Set(scheduled.keys)
        let coverage = snapshot.resetCredits.map { ResetCreditDisplay($0, now: now, cached: false) }
        // A response containing only reset credits says nothing about the
        // quota cycle. Passing it to the engine disarms recovery tracking.
        let hasWindows = snapshot.fiveHour != nil || snapshot.weekly != nil
        let consistentCredits = coverage?.details != .inconsistent
        let (quota, credits) = L10n.$languageOverride.withValue(NavewayPreferences.shared.language.codexMeterLanguage) {
            (hasWindows ? engine.quotaRequests(snapshot, options: options, now: now) : [],
             consistentCredits ? engine.creditRequests(snapshot, options: options, now: now, pendingIdentifiers: pendingIDs) : [])
        }
        // The server can cap the card list or omit dates. Known cards can be
        // scheduled, but an omitted card is not evidence that it was used.
        if consistentCredits, snapshot.resetCredits?.availableCount == 0 || coverage?.allExpiriesKnown == true {
            let wanted = Set(credits.map(\.id))
            let obsolete = pendingIDs.filter { $0.hasPrefix(engine.creditPrefix) && !wanted.contains($0) }
            if !obsolete.isEmpty { delivery.remove(obsolete.sorted()) }
        }
        message = nil
        let removalRevision = windowRemovalRevision
        for request in quota + credits {
            guard !Task.isCancelled, let submissionTime = freshDate(for: snapshot) else { break }
            let fiveHour = request.id.hasPrefix(engine.prefix + "quota.fiveHour.")
            if fiveHour && removalRevision != windowRemovalRevision { continue }
            // A short-lived credit can expire while a preceding add is suspended,
            // even if the account snapshot itself is still fresh.
            if case .creditExpiry = request.kind, let expiry = coverage?.earliestExpiry,
               expiry <= submissionTime || submissionTime < now {
                let valid = engine.creditRequests(snapshot, options: options, now: submissionTime, pendingIdentifiers: pendingIDs)
                guard valid.contains(where: { $0.id == request.id && $0.deliveryAt == request.deliveryAt }) else { continue }
            }
            let previous = scheduled[request.id]
            // Only replace a scheduled reminder while it is still in the future.
            let changed = previous.map { $0.title != request.title || $0.body != request.body } ?? false
            if previous == nil || (changed && (request.deliveryAt ?? .distantPast) > submissionTime) {
                let content = UNMutableNotificationContent()
                content.title = request.title
                content.body = request.body
                content.sound = .default
                let trigger = request.deliveryAt.map {
                    UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSince(submissionTime)), repeats: false)
                }
                do {
                    try await delivery.submit(UNNotificationRequest(identifier: request.id, content: content, trigger: trigger))
                } catch {
                    if Task.isCancelled || (fiveHour && removalRevision != windowRemovalRevision) { continue }
                    message = "Some Codex notifications could not be scheduled. Naveway will retry on the next check."
                    continue
                }
                if fiveHour && removalRevision != windowRemovalRevision {
                    // Immediate submissions can already be in Notification
                    // Center when the async add returns. Leave weekly alerts alone.
                    delivery.remove([request.id])
                    delivery.removeDelivered([request.id])
                    continue
                }
            }
            engine.acknowledge(request, now: submissionTime)
        }
        persistState()
        return !Task.isCancelled && options.anyEnabled
    }

    private func persistState() {
        defaults.set(try? JSONEncoder().encode(engine.state), forKey: stateKey)
    }

    private func persistOptions() {
        defaults.set(try? JSONEncoder().encode(options), forKey: optionsKey)
    }
}

struct QuotaReminderSettings: View {
    let reminders: QuotaReminders
    var permission: NavewayPermissionState = NavewayPermission.notifications.state

    var body: some View {
        let showsFiveHour = reminders.fiveHourAvailable != false
        Section("Codex Account Notifications") {
            Toggle("Low quota", isOn: binding(\.lowQuotaEnabled))
            Toggle("Quota recovery", isOn: binding(\.recoveryEnabled))
            Picker("Remaining quota thresholds", selection: binding(\.thresholds)) {
                Text("20% and 10%").tag(QuotaAlertThresholds.twentyAndTen)
                Text("10%").tag(QuotaAlertThresholds.ten)
                Text("5%").tag(QuotaAlertThresholds.five)
            }
            if reminders.needsWindow {
                let help: LocalizedStringKey = showsFiveHour
                    ? "Low quota and recovery alerts need an active window. Choose a window below."
                    : "Only the 7-day window is available. Turn it on for low quota or recovery alerts."
                Label(help, systemImage: "bell.slash")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Enable 7-day window") {
                    Task { await reminders.update(\.weeklyEnabled, to: true) }
                }
            } else if !showsFiveHour {
                Text("Codex only reports a 7-day window for this account.").foregroundStyle(.secondary)
            }
            if showsFiveHour {
                Toggle("5-hour window", isOn: binding(\.fiveHourEnabled))
            }
            Toggle("7-day window", isOn: binding(\.weeklyEnabled))
            Toggle("Reset credit expiry", isOn: binding(\.creditExpiryEnabled))
            if reminders.options.creditExpiryEnabled {
                Picker("Notify before expiry", selection: binding(\.creditLeadTime)) {
                    Text("Three days and one day").tag(CreditExpiryLeadTime.threeDaysAndOneDay)
                    Text("Three days").tag(CreditExpiryLeadTime.threeDays)
                    Text("One day").tag(CreditExpiryLeadTime.oneDay)
                }
            }
            if reminders.options.anyEnabled || reminders.notificationsBlocked {
                NavewayPermissionNotice(state: permission)
            }
            if let message = reminders.message, !reminders.notificationsBlocked {
                Text(LocalizedStringKey(message)).foregroundStyle(.secondary)
            }
        }
        .disabled(reminders.changing)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ReminderOptions, Value>) -> Binding<Value> {
        Binding(get: { reminders.options[keyPath: keyPath] },
                set: { value in Task { await reminders.update(keyPath, to: value) } })
    }
}
