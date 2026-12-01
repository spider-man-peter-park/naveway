import CodexMeterCore
import SwiftUI
import UserNotifications

final class NavewayNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NavewayNotifications()

    @MainActor
    func isAuthorized() async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    @MainActor
    func authorize() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return try await center.requestAuthorization(options: [.alert, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

@MainActor
@Observable
final class QuotaReminders {
    private(set) var options: ReminderOptions
    private(set) var message: String?
    private(set) var changing = false
    private var engine: ReminderEngine
    private var fiveHourAvailable: Bool?
    @ObservationIgnored private var worker: Task<Void, Never>?
    private let optionsKey: String
    private let stateKey: String
    private let home: URL
    private let defaults: UserDefaults
    private let isAuthorized: @MainActor () async -> Bool
    private let requestAuthorization: @MainActor () async throws -> Bool
    private let readQuota: @MainActor (URL) async throws -> QuotaSnapshot
    private static let permissionMessage = "Allow notifications for Naveway in System Settings."

    init(home: URL = CodexUsageSections.codexHome,
         defaults: UserDefaults = .standard,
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

    func update<Value>(_ keyPath: WritableKeyPath<ReminderOptions, Value>, to value: Value) async {
        guard !changing else { return }
        var next = options
        next[keyPath: keyPath] = value
        changing = true
        defer {
            changing = false
            start()
        }
        do {
            if next.anyEnabled, !options.anyEnabled,
               try await requestAuthorization() == false {
                message = Self.permissionMessage
                return
            }
        } catch {
            message = error.localizedDescription
            return
        }
        worker?.cancel()
        let previous = worker
        worker = nil
        await previous?.value
        if fiveHourAvailable == false { next.fiveHourEnabled = false }
        if options.recoveryEnabled && !next.recoveryEnabled { engine.resetRecoveryTracking() }
        let removingCredits = options.creditExpiryEnabled
            && (!next.creditExpiryEnabled || options.creditLeadTime != next.creditLeadTime)
        options = next
        persistOptions()
        persistState()
        if removingCredits {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)
                .filter { $0.hasPrefix(engine.creditPrefix) })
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
        guard let available else { return }
        fiveHourAvailable = available
        guard !available, options.fiveHourEnabled else { return }
        options.fiveHourEnabled = false
        persistOptions()
    }

    @discardableResult
    func pollOnce() async -> Bool {
        guard options.anyEnabled, !Task.isCancelled else { return false }
        let permitted = await isAuthorized()
        guard !Task.isCancelled else { return false }
        guard permitted else {
            message = Self.permissionMessage
            return false
        }

        do {
            let snapshot = try await readQuota(home)
            guard !Task.isCancelled else { return false }
            if ReminderEngine.isFresh(snapshot, now: Date()),
               snapshot.fiveHour != nil || snapshot.weekly != nil {
                applyWindowAvailability(snapshot.fiveHour != nil)
            }
            guard options.anyEnabled else { return false }
            return await deliver(snapshot)
        } catch {
            guard !Task.isCancelled else { return false }
            message = "Codex quota could not be checked using the current sign-in."
            return true
        }
    }

    private func deliver(_ snapshot: QuotaSnapshot) async -> Bool {
        let now = Date()
        guard ReminderEngine.isFresh(snapshot, now: now) else { return true }
        let permitted = await isAuthorized()
        guard !Task.isCancelled else { return false }
        guard permitted else {
            message = Self.permissionMessage
            return false
        }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return false }
        let pendingIDs = Set(pending.map(\.identifier))
        let quota = engine.quotaRequests(snapshot, options: options, now: now)
        let credits = engine.creditRequests(snapshot, options: options, now: now, pendingIdentifiers: pendingIDs)
        if let summary = snapshot.resetCredits, summary.availableCount == 0 || summary.credits != nil {
            let wanted = Set(credits.map(\.id))
            center.removePendingNotificationRequests(withIdentifiers: pendingIDs.filter {
                $0.hasPrefix(engine.creditPrefix) && !wanted.contains($0)
            }.sorted())
        }
        message = nil
        for request in quota + credits {
            guard !Task.isCancelled else { break }
            if !pendingIDs.contains(request.id) {
                let content = UNMutableNotificationContent()
                content.title = request.title
                content.body = request.body
                content.sound = .default
                let trigger = request.deliveryAt.map {
                    UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false)
                }
                do {
                    try await center.add(UNNotificationRequest(identifier: request.id, content: content, trigger: trigger))
                } catch {
                    message = error.localizedDescription
                    continue
                }
            }
            engine.acknowledge(request, now: now)
        }
        persistState()
        return !Task.isCancelled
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
    let fiveHourAvailable: Bool?

    var body: some View {
        Section("Codex Account Notifications") {
            Toggle("Low quota", isOn: binding(\.lowQuotaEnabled))
            Toggle("Quota recovery", isOn: binding(\.recoveryEnabled))
            Picker("Remaining quota thresholds", selection: binding(\.thresholds)) {
                Text("20% and 10%").tag(QuotaAlertThresholds.twentyAndTen)
                Text("10%").tag(QuotaAlertThresholds.ten)
                Text("5%").tag(QuotaAlertThresholds.five)
            }
            if fiveHourAvailable != false {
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
            if let message = reminders.message { Text(message).foregroundStyle(.secondary) }
        }
        .disabled(reminders.changing)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ReminderOptions, Value>) -> Binding<Value> {
        Binding(get: { reminders.options[keyPath: keyPath] },
                set: { value in Task { await reminders.update(keyPath, to: value) } })
    }
}
