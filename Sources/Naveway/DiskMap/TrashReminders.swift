import AppKit
import Combine
import Darwin
import Foundation
import SwiftUI
import UserNotifications

enum TrashReminderRule: Int, CaseIterable, Sendable {
    case off = 0, additions = -1, mb500 = 500, gb1 = 1000, gb5 = 5000, gb10 = 10000, gb20 = 20000

    var threshold: Int64 { Int64(max(0, rawValue)) * 1_000_000 }

    func shouldNotify(from previous: TrashReading, to current: TrashReading) -> Bool {
        switch self {
        case .off: false
        case .additions: !current.items.isSubset(of: previous.items)
        default: previous.bytes < threshold && current.bytes >= threshold
        }
    }
}

struct TrashReading: Sendable {
    var items: Set<InventoryItem.Identity> = []
    var bytes: Int64 = 0

    static func measure(home: URL, rule: TrashReminderRule, identity: InventoryItem.Identity) throws -> Self {
        try Task.checkCancellation()
        let scope = DiskMapScope.homeTrash(home: home)
        guard let root = scope.trashFolder, rule != .off else { throw DiskMapScope.TrashError.unavailable }
        func checkRoot() throws {
            var info = stat()
            guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_dev == identity.device, info.st_ino == identity.inode else {
                throw DiskMapScope.TrashError.changed
            }
        }
        try checkRoot()
        if rule == .additions {
            var result = Self()
            let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [],
                                                                     options: [.skipsHiddenFiles])
            for url in urls {
                try Task.checkCancellation()
                var info = stat()
                guard lstat(url.path, &info) == 0 else {
                    if errno == ENOENT { continue }
                    throw DiskMapScope.TrashError.unavailable
                }
                guard info.st_dev == identity.device,
                      info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFDIR else { continue }
                result.items.insert(.init(device: info.st_dev, inode: info.st_ino))
            }
            try checkRoot()
            return result
        }
        let report = try scope.scan(root, includeMountedVolumes: false)
        guard report.nodes.first?.identity == identity, report.progress.unreadable == 0 else {
            throw DiskMapScope.TrashError.unavailable
        }
        return Self(bytes: report.progress.allocated)
    }
}

@MainActor @Observable
final class TrashReminders {
    enum State: Equatable { case off, checking, monitoring, notifications, unavailable, failed }
    nonisolated static let identifier = "naveway.trash.review"
    static let key = "naveway.trash.reminders"
    static let shared = TrashReminders(home: FileManager.default.homeDirectoryForCurrentUser, defaults: .standard,
        allowed: { await NavewayNotifications.shared.isAuthorized() },
        withdraw: ReviewNotificationDelivery.withdrawSystemRequest,
        deliver: { try await UNUserNotificationCenter.current().add($0) })

    private(set) var rule: TrashReminderRule
    private(set) var state = State.off
    private let home: URL
    private let defaults: UserDefaults
    private let allowed: () async -> Bool
    private let delivery: ReviewNotificationDelivery
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activation: AnyCancellable?
    @ObservationIgnored private var permissionCheck: Task<Void, Never>?

    init(home: URL, defaults: UserDefaults, allowed: @escaping () async -> Bool,
         withdraw: @escaping ReviewNotificationDelivery.Withdraw = { _ in },
         deliver: @escaping ReviewNotificationDelivery.Submit) {
        self.home = home
        self.defaults = defaults
        self.allowed = allowed
        delivery = ReviewNotificationDelivery(submit: deliver, withdraw: withdraw)
        rule = TrashReminderRule(rawValue: defaults.integer(forKey: Self.key)) ?? .off
        activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.recheckPermission() }
    }

    deinit {
        task?.cancel()
        permissionCheck?.cancel()
    }

    // A settings change can happen while the review is closed. Keep the existing
    // baseline when access is unchanged so activation cannot swallow a pending event.
    func recheckPermission() {
        guard state == .monitoring || state == .notifications else { return }
        permissionCheck?.cancel()
        permissionCheck = Task { [weak self, allowed, state] in
            let authorized = await allowed()
            guard !Task.isCancelled, let self, self.state == state else { return }
            if authorized && state == .notifications {
                self.start()
            } else if !authorized && state == .monitoring {
                self.delivery.invalidate()
                self.task?.cancel()
                self.task = nil
                self.state = .notifications
            }
        }
    }

    func update(_ value: TrashReminderRule) {
        if value == rule && (state == .checking || state == .monitoring) { return }
        rule = value
        defaults.set(value.rawValue, forKey: Self.key)
        start()
    }

    func start() {
        delivery.invalidate()
        permissionCheck?.cancel()
        permissionCheck = nil
        task?.cancel()
        guard rule != .off else { task = nil; state = .off; return }
        state = .checking
        task = Task { [weak self, home, rule, allowed, delivery] in
            guard await allowed() else {
                if !Task.isCancelled { self?.state = .notifications }
                return
            }
            guard !Task.isCancelled else { return }
            do {
                let trash = home.appendingPathComponent(".Trash", isDirectory: true)
                let descriptor = Darwin.open(trash.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard descriptor >= 0 else { throw DiskMapScope.TrashError.unavailable }
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
                    close(descriptor)
                    throw DiskMapScope.TrashError.unavailable
                }
                let identity = InventoryItem.Identity(device: info.st_dev, inode: info.st_ino)
                let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                    eventMask: [.write, .delete, .rename, .revoke], queue: .global(qos: .utility))
                watcher.setEventHandler { continuation.yield(()) }
                watcher.setCancelHandler { close(descriptor); continuation.finish() }
                watcher.resume()
                defer { watcher.cancel() }

                func read() async throws -> TrashReading {
                    let work = Task.detached(priority: .utility) { try TrashReading.measure(home: home, rule: rule, identity: identity) }
                    let result = try await withTaskCancellationHandler {
                        try await work.value
                    } onCancel: {
                        work.cancel()
                    }
                    try Task.checkCancellation()
                    return result
                }
                var last = try await read()
                self?.state = .monitoring
                for await _ in events {
                    try await Task.sleep(for: .milliseconds(550))
                    guard await allowed() else {
                        if !Task.isCancelled { self?.state = .notifications }
                        return
                    }
                    try Task.checkCancellation()
                    let next = try await read()
                    defer { last = next }
                    guard rule.shouldNotify(from: last, to: next) else { continue }
                    do {
                        try await delivery.post(Self.request(rule: rule, bytes: next.bytes))
                    } catch {
                        if !Task.isCancelled { self?.state = .failed }
                        return
                    }
                }
            } catch {
                if !Task.isCancelled { self?.state = .unavailable }
            }
        }
    }

    static func request(rule: TrashReminderRule, bytes: Int64) -> UNNotificationRequest {
        let preferences = NavewayPreferences.shared
        let content = UNMutableNotificationContent()
        let size = bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(preferences.locale))
        content.title = rule == .additions ? preferences.text("New items in Trash")
            : String(format: preferences.text("Trash is using %@"), size)
        content.body = preferences.text("Open to review Trash on this Mac.")
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }
}

struct TrashReminderControls: View {
    let reminders: TrashReminders
    var notifications: NavewayPermissionState = NavewayPermission.notifications.state
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Trash reminders", selection: Binding(get: { reminders.rule }, set: reminders.update)) {
                    Text("Off").tag(TrashReminderRule.off)
                    Text("When visible items are added").tag(TrashReminderRule.additions)
                    ForEach(TrashReminderRule.allCases.filter { $0.threshold > 0 }, id: \.self) { rule in
                        let size = rule.threshold.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
                        Text("When Trash reaches \(size)").tag(rule)
                    }
                }.fixedSize()
                if reminders.state == .checking { ProgressView().controlSize(.small) }
                if reminders.state == .monitoring {
                    Label("Monitoring Trash", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            if reminders.rule != .off {
                Text("Checks your home folder’s Trash when it changes. Alerts contain no filenames. Nothing is emptied automatically.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if reminders.state == .notifications {
                    NavewayPermissionNotice(state: notifications)
                        .onChange(of: notifications.access) {
                            guard reminders.state == .notifications else { return }
                            if notifications.access == .granted || notifications.access == .quiet { reminders.start() }
                        }
                } else if reminders.state == .unavailable || reminders.state == .failed {
                    if reminders.state == .failed {
                        Text("Naveway couldn’t deliver a Trash reminder.")
                    } else {
                        Text("Trash monitoring is paused. Check access in System Settings, then try again.")
                    }
                    HStack {
                        Button("Retry Folder Monitoring") { reminders.start() }
                        if reminders.state == .unavailable,
                           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security#Privacy_AllFiles") {
                            Link("Open Privacy & Security Settings", destination: url)
                        }
                    }
                }
            }
        }
    }
}
