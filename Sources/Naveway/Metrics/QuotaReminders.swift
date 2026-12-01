import CodexMeterCore
import SwiftUI
import UserNotifications

final class NavewayNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NavewayNotifications()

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
    @ObservationIgnored private var worker: Task<Void, Never>?
    private static let optionsKey = "naveway.quota.options"
    private let stateKey: String
    private let home: URL

    init() {
        home = CodexUsageSections.codexHome
        let scope = Data(home.standardizedFileURL.path.utf8).base64EncodedString()
        stateKey = "naveway.quota.state." + scope
        let defaults = UserDefaults.standard
        options = defaults.data(forKey: Self.optionsKey)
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
        defer { changing = false }
        do {
            if next.anyEnabled, !options.anyEnabled,
               try await NavewayNotifications.shared.authorize() == false {
                message = "Allow notifications for Naveway in System Settings."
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
        if options.recoveryEnabled && !next.recoveryEnabled { engine.resetRecoveryTracking() }
        let removingCredits = options.creditExpiryEnabled
            && (!next.creditExpiryEnabled || options.creditLeadTime != next.creditLeadTime)
        options = next
        UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: Self.optionsKey)
        persistState()
        if removingCredits {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)
                .filter { $0.hasPrefix(engine.creditPrefix) })
        }
        message = nil
        start()
    }

    func start() {
        guard worker == nil, options.anyEnabled else { return }
        UNUserNotificationCenter.current().delegate = NavewayNotifications.shared
        worker = Task { [weak self] in
            let client = AppServerClient()
            while !Task.isCancelled, let home = self?.home {
                do {
                    let snapshot = try await client.readQuota(codexHome: home)
                    guard !Task.isCancelled else { return }
                    await self?.deliver(snapshot)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.message = "Codex quota could not be checked using the current sign-in."
                }
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    private func deliver(_ snapshot: QuotaSnapshot) async {
        let now = Date()
        guard ReminderEngine.isFresh(snapshot, now: now) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard !Task.isCancelled else { return }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            message = "Allow notifications for Naveway in System Settings."
            return
        }
        let pending = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return }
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
    }

    private func persistState() {
        UserDefaults.standard.set(try? JSONEncoder().encode(engine.state), forKey: stateKey)
    }
}

struct QuotaReminderSettings: View {
    let reminders: QuotaReminders

    var body: some View {
        Section("Codex Account Notifications") {
            Toggle("Low quota", isOn: binding(\.lowQuotaEnabled))
            Toggle("Quota recovery", isOn: binding(\.recoveryEnabled))
            Picker("Remaining quota thresholds", selection: binding(\.thresholds)) {
                Text("20% and 10%").tag(QuotaAlertThresholds.twentyAndTen)
                Text("10%").tag(QuotaAlertThresholds.ten)
                Text("5%").tag(QuotaAlertThresholds.five)
            }
            Toggle("5-hour window", isOn: binding(\.fiveHourEnabled))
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
