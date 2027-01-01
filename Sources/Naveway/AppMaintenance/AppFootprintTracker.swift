import AppKit
import CoreServices
import UserNotifications

struct AppRemovalCheck {
    private var previous: Set<String>?
    private(set) var waitingForExit: Set<String> = []

    mutating func update(scan: AppRootScan, history: InstallHistory, running: Set<String>,
                         registered: (String) -> [URL]) -> Set<String> {
        let installed = Set(scan.apps.keys)
        let absent = (previous ?? installed).subtracting(installed)
        var missing = Set<String>()
        var waiting = Set<String>()
        waitingForExit.removeAll()
        for id in absent {
            guard let spelling = history.known[id]?.last?.bundleID else { continue }
            let blockers = running.filter { InstallHistory.protects(id, running: $0) }
            if !blockers.isEmpty {
                waitingForExit.formUnion(blockers)
                waiting.insert(id)
                continue
            }
            switch history.status(for: id, scan: scan, registered: registered(spelling), running: []) {
            case .removed: missing.insert(id)
            case .incomplete, .installed: waiting.insert(id)
            case .untracked: break
            }
        }
        previous = installed.union(waiting)
        return missing
    }
}

enum AppRemovalNotification {
    static let identifier = "naveway.leftovers"
    private static let bundleIDsKey = "removedAppBundleIDs"

    static func request(_ filter: LeftoverReviewFilter, title: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = filter.display
        content.userInfo = [bundleIDsKey: filter.bundleIDs.sorted()]
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    static func identifiers(in content: UNNotificationContent) -> [String] {
        content.userInfo[bundleIDsKey] as? [String] ?? []
    }
}

@MainActor
final class AppFootprintTracker: ObservableObject {
    enum Notice {
        case recorded(Int)
        case removed(LeftoverReviewFilter)
        case failure(String)
    }

    static let shared = AppFootprintTracker()
    private let store: UserDefaults?
    private let isolatedRoot: URL?
    private let delivery: ReviewNotificationDelivery
    var optionalRootPaths: Set<String> { isolatedRoot == nil ? history.optionalRootPaths : [] }
    var roots: [URL] { isolatedRoot.map { [$0] } ?? history.roots }
    private let key = "appMaintenance.history.v1"
    private let watchKey = "appMaintenance.watch.v1"
    @Published private(set) var history: InstallHistory
    @Published private(set) var watching: Bool
    @Published private(set) var busy = false
    @Published private(set) var notice: Notice?
    @Published private(set) var watchUnavailable = false
    @Published private(set) var revision = 0
    private var watcher: AppFolderEvents?
    private var work: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var removalCheck = AppRemovalCheck()
    private var exitObservers: [AppExitObservation] = []

    private init() {
        let defaults = UserDefaults.standard
        store = defaults
        isolatedRoot = nil
        delivery = ReviewNotificationDelivery(submit: { try await UNUserNotificationCenter.current().add($0) },
                                              withdraw: ReviewNotificationDelivery.withdrawSystemRequest)
        history = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(InstallHistory.self, from: $0) } ?? InstallHistory()
        watching = defaults.bool(forKey: watchKey)
    }

    // The diagnostic uses one temporary root, in-memory history and a local notification receiver.
    init(isolatedRoot: URL, withdraw: @escaping ReviewNotificationDelivery.Withdraw = { _ in },
         deliver: @escaping ReviewNotificationDelivery.Submit) {
        self.isolatedRoot = isolatedRoot
        delivery = ReviewNotificationDelivery(submit: deliver, withdraw: withdraw)
        store = nil
        history = InstallHistory()
        watching = false
    }

    func restore() {
        if watching, watcher == nil { scheduleWatch(); refresh() }
    }

    func add(root: URL) {
        let path = root.resolvingSymlinksInPath().standardizedFileURL.path
        if !history.roots.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == path }) {
            history.customRoots.append(path); save()
        }
        if watching { scheduleWatch() }
        refresh()
    }

    func forget(root: String) {
        history.customRoots.removeAll { $0 == root }
        // Receipts from a removed root remain protected until it is added and inspected again.
        save()
        if watching { scheduleWatch() }
        refresh()
    }

    func setWatching(_ enabled: Bool) {
        guard watching != enabled else {
            if enabled { restore() }
            return
        }
        delivery.invalidate()
        watching = enabled
        store?.set(enabled, forKey: watchKey)
        removalCheck = AppRemovalCheck()
        exitObservers.removeAll()
        scheduleWatch()
        if enabled { refresh() }
    }

    func refresh() {
        work?.cancel()
        busy = true
        let roots = self.roots, optional = optionalRootPaths
        work = Task {
            let worker = Task.detached(priority: .utility) { try AppRootScan.read(roots: roots, optionalMissing: optional) }
            do {
                let scan = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                history.record(scan)
                save()
                let missing = watching ? checkRemovals(in: scan) : []
                if !missing.isEmpty {
                    let filter = LeftoverReviewFilter(Array(missing))
                    notice = .removed(filter)
                    let title = NavewayPreferences.shared.text("Review app leftovers")
                    try await delivery.post(AppRemovalNotification.request(filter, title: title))
                } else if !scan.incomplete.isEmpty {
                    notice = .failure(scan.firstDeniedPath == nil
                        ? "Some installation folders could not be verified. Cleanup stays unavailable until a complete scan."
                        : "Installation access is incomplete. Check the folder permissions and refresh before reviewing leftovers.")
                } else {
                    notice = .recorded(scan.apps.count)
                }
                if !Task.isCancelled { busy = false }
            } catch {
                if !Task.isCancelled { busy = false; notice = .failure(error.localizedDescription) }
            }
        }
    }

    private func checkRemovals(in scan: AppRootScan) -> Set<String> {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let ids = Set(running.compactMap(\.bundleIdentifier))
        let missing = removalCheck.update(scan: scan, history: history, running: ids, registered: registeredCopies)
        exitObservers = running.compactMap { app in
            guard let id = app.bundleIdentifier, removalCheck.waitingForExit.contains(id) else { return nil }
            return AppExitObservation(app) { [weak self] in self?.queueRefresh() }
        }
        return missing
    }

    var runningIDs: Set<String> { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }
    func registeredCopies(id: String) -> [URL] {
        var spellings = Set(history.known[id.lowercased()]?.map(\.bundleID) ?? [])
        spellings.insert(id)
        return spellings.flatMap { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
    }

    private func save() {
        if let store, let data = try? JSONEncoder().encode(history) { store.set(data, forKey: key) }
        revision += 1
    }
    private func scheduleWatch() {
        debounce?.cancel()
        watchUnavailable = false
        watcher = nil
        guard watching else { return }
        watcher = AppFolderEvents(roots: roots) { [weak self] in self?.queueRefresh() }
        watchUnavailable = watcher == nil
    }
    private func queueRefresh() {
        guard watching else { return }
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { refresh() }
        }
    }
}

private final class AppExitObservation {
    private let app: NSRunningApplication
    private let observation: NSKeyValueObservation

    init(_ app: NSRunningApplication, onExit: @escaping @MainActor () -> Void) {
        self.app = app
        // Initial delivery covers an exit between the inventory and observation.
        observation = app.observe(\.isTerminated, options: [.initial, .new]) { _, change in
            guard change.newValue == true else { return }
            Task { @MainActor in onExit() }
        }
    }

    deinit {
        // The KVO token alone does not keep NSRunningApplication alive through removal.
        withExtendedLifetime(app) { observation.invalidate() }
    }
}

private final class AppFolderEvents {
    private final class Callback {
        let notify: @MainActor () -> Void
        init(_ notify: @escaping @MainActor () -> Void) { self.notify = notify }
    }

    private let stream: FSEventStreamRef

    init?(roots: [URL], changed: @escaping @MainActor () -> Void) {
        let callback = Callback(changed)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { pointer in
                if let pointer { _ = Unmanaged<Callback>.fromOpaque(pointer).retain() }
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<Callback>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let receive: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in callback.notify() }
        }
        let created = withExtendedLifetime(callback) {
            FSEventStreamCreate(nil, receive, &context, roots.map(\.path) as CFArray,
                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.5,
                                FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        }
        guard let created else { return nil }
        FSEventStreamSetDispatchQueue(created, .main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream = created
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
