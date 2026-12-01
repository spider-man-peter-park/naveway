import AppKit
import CoreServices
import UserNotifications

@MainActor
final class AppFootprintTracker: ObservableObject {
    static let shared = AppFootprintTracker()
    private let store = UserDefaults.standard
    private let key = "appMaintenance.history.v1"
    private let watchKey = "appMaintenance.watch.v1"
    @Published private(set) var history: InstallHistory
    @Published private(set) var watching: Bool
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var revision = 0
    private var watcher: FSEventStreamRef?
    private var work: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var lastSeen: Set<String>?

    private init() {
        history = store.data(forKey: key).flatMap { try? JSONDecoder().decode(InstallHistory.self, from: $0) } ?? InstallHistory()
        watching = store.bool(forKey: watchKey)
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
        watching = enabled
        store.set(enabled, forKey: watchKey)
        lastSeen = nil
        scheduleWatch()
        if enabled { refresh() }
    }

    func refresh() {
        work?.cancel()
        busy = true
        let roots = history.roots, optional = history.optionalRootPaths
        work = Task {
            let worker = Task.detached(priority: .utility) { try AppRootScan.read(roots: roots, optionalMissing: optional) }
            do {
                let scan = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                let installed = Set(scan.apps.keys)
                let previous = lastSeen ?? installed
                history.record(scan)
                save()
                var missing = Set<String>(), waiting = Set<String>()
                for id in previous.subtracting(installed) {
                    guard let spelling = history.known[id]?.last?.bundleID else { continue }
                    switch history.status(for: id, scan: scan, registered: registeredCopies(id: spelling), running: runningIDs) {
                    case .removed: missing.insert(id)
                    case .incomplete, .installed: waiting.insert(id)
                    case .untracked: break
                    }
                }
                lastSeen = installed.union(waiting)
                if watching && !missing.isEmpty {
                    let display = missing.sorted().joined(separator: ", ")
                    notice = "Removed apps ready for leftover review: \(display)"
                    let content = UNMutableNotificationContent()
                    content.title = "Review app leftovers"
                    content.body = display
                    try? await UNUserNotificationCenter.current().add(.init(identifier: "naveway.leftovers", content: content, trigger: nil))
                } else {
                    notice = "Recorded \(scan.apps.count) installed bundle identifiers."
                }
                busy = false
            } catch {
                if !Task.isCancelled { busy = false; notice = error.localizedDescription }
            }
        }
    }

    var runningIDs: Set<String> { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }
    func registeredCopies(id: String) -> [URL] {
        var spellings = Set(history.known[id.lowercased()]?.map(\.bundleID) ?? [])
        spellings.insert(id)
        return spellings.flatMap { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(history) { store.set(data, forKey: key) }
        revision += 1
    }
    private func scheduleWatch() {
        debounce?.cancel()
        if let watcher {
            FSEventStreamStop(watcher); FSEventStreamInvalidate(watcher); FSEventStreamRelease(watcher)
            self.watcher = nil
        }
        guard watching else { return }
        let roots = history.roots.map(\.path)
        var context = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, _, _, _, _, _ in
            Task { @MainActor in AppFootprintTracker.shared.queueRefresh() }
        }
        watcher = FSEventStreamCreate(nil, callback, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                      1.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        guard let watcher else { notice = "macOS could not start watching these application folders."; return }
        FSEventStreamSetDispatchQueue(watcher, .main)
        if !FSEventStreamStart(watcher) {
            FSEventStreamInvalidate(watcher); FSEventStreamRelease(watcher)
            self.watcher = nil
            notice = "macOS could not start watching these application folders."
        }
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
