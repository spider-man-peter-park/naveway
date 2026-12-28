import AppKit
import Foundation
import ServiceManagement
import SwiftUI

final class CleanupDiscovery {
    private var failures: Set<String> = []
    private(set) var firstDeniedPath: URL?
    var unreadable: Int { failures.count }

    func record(_ error: Error, at folder: URL) {
        let state = SharedStorageReading.failureState(error as NSError)
        guard state != .missing else { return }
        if state == .permissionDenied, firstDeniedPath == nil { firstDeniedPath = folder }
        // Count an inaccessible parent once when its descendants are also unreachable.
        guard !failures.contains(folder.deletingLastPathComponent().path) else { return }
        failures.insert(folder.path)
    }

    func item(at url: URL, directory: Bool) -> InventoryItem? {
        do {
            return try InventoryItem(checking: url, directory: directory)
        } catch {
            record(error, at: url.deletingLastPathComponent())
            return nil
        }
    }
}

struct CleanupCandidate: Identifiable, Sendable {
    let item: InventoryItem
    let root: URL
    let isDirectory: Bool
    let category: String
    var sidecars: [URL] = []
    var affectedBrowsers: Set<String> = []
    var browserCategory: (format: String, name: String)? = nil
    var id: URL { item.id }

    @MainActor func title(using preferences: NavewayPreferences) -> String {
        guard let browserCategory else { return preferences.text(category) }
        return String(format: preferences.text(browserCategory.format), browserCategory.name)
    }

    static func appData(bundleID: String, home: URL, discovery: CleanupDiscovery = .init()) -> [Self] {
        guard validBundleID(bundleID) else { return [] }
        return candidates(in: home, discovery: discovery, specs: [
            ("Library/Caches", bundleID, "Caches", true),
            ("Library/Application Support", bundleID, "Application Support", true),
            ("Library/Preferences", bundleID + ".plist", "Preferences", false),
            ("Library/Saved Application State", bundleID + ".savedState", "Saved State", true)
        ]).filter { entry in
            do {
                try entry.item.verifyReadable()
                return true
            } catch {
                discovery.record(error, at: entry.isDirectory ? entry.id : entry.root)
                return false
            }
        }
    }

    static func validBundleID(_ value: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    static func browserCaches(home: URL, discovery: CleanupDiscovery = .init()) -> [Self] {
        let safari = candidates(in: home, discovery: discovery, specs: [
            ("Library/Caches", "com.apple.Safari", "Safari Cache", true),
            ("Library/Containers/com.apple.Safari/Data/Library/Caches", "com.apple.Safari", "Safari Container Cache", true)
        ]).map { candidate in
            var result = candidate
            result.affectedBrowsers = ["com.apple.Safari"]
            return result
        }
        return safari + BrowserProfileCleanup.candidates(home: home, caches: true, discovery: discovery)
    }

    static func browserPrivacyData(home: URL, discovery: CleanupDiscovery = .init()) -> [Self] {
        let safari = candidates(in: home, discovery: discovery, specs: [
            ("Library/Safari", "History.db", "Safari Local History", false),
            ("Library/Containers/com.apple.Safari/Data/Library/Cookies", "Cookies.binarycookies", "Safari Cookies", false)
        ]).map { candidate in
            var result = candidate
            result.sidecars = databaseSidecars(candidate.item.url)
            result.affectedBrowsers = ["com.apple.Safari"]
            return result
        }
        return safari + BrowserProfileCleanup.candidates(home: home, caches: false, discovery: discovery)
    }

    static func databaseSidecars(_ url: URL) -> [URL] {
        ["-wal", "-shm", "-journal"].map { URL(fileURLWithPath: url.path + $0) }
    }

    static let sidecarWarning = "A database journal or shared memory file is present. Quit the browser and rescan to keep the files together."

    func verifyReady() throws {
        try item.verify(in: root, directory: isDirectory, unchanged: true)
        for sidecar in sidecars {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: sidecar.path)
                throw CocoaError(.fileWriteNoPermission, userInfo: [
                    NSLocalizedDescriptionKey: Self.sidecarWarning
                ])
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            }
        }
    }

    static func requireAppsClosed(_ bundleIDs: Set<String>, running: [String]) throws {
        let normalized = bundleIDs.map { $0.lowercased() }
        guard !running.contains(where: { runningID in
            let id = runningID.lowercased()
            return normalized.contains { base in
                id == base || id == base + ".helper" || id.hasPrefix(base + ".helper.")
            }
        }) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Quit the associated applications before moving their data to Trash."
            ])
        }
    }

    static func launchAgents(home: URL) -> [Self] {
        let root = home.appendingPathComponent("Library/LaunchAgents").standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path else { return [] }
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)) ?? []
        return children.sorted { $0.path < $1.path }.compactMap { url in
            guard url.pathExtension == "plist", let item = InventoryItem(url: url) else { return nil }
            return Self(item: item, root: root, isDirectory: false, category: "User LaunchAgent")
        }
    }

    private static func candidates(in home: URL, discovery: CleanupDiscovery = .init(),
                                   specs: [(String, String, String, Bool)]) -> [Self] {
        specs.compactMap { folder, name, category, directory in
            let root = home.appendingPathComponent(folder).standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { return nil }
            let url = root.appendingPathComponent(name)
            guard let item = discovery.item(at: url, directory: directory) else { return nil }
            return Self(item: item, root: root, isDirectory: directory, category: category)
        }
    }
}

struct AppDataScan: Sendable {
    let candidates: [CleanupCandidate]
    let unreadable: Int
    let deniedFolder: URL?

    static func deniedLocation(_ error: Error) -> URL? {
        let details = error as NSError
        guard SharedStorageReading.failureState(details) == .permissionDenied,
              let path = details.userInfo[NSFilePathErrorKey] as? String else { return nil }
        return URL(fileURLWithPath: path)
    }
}

struct AppDataReadWarning: View {
    let scan: AppDataScan
    let reviewDenied: URL?

    var body: some View {
        if scan.unreadable > 0 {
            Text("Some associated data could not be read and is excluded from this review.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            StorageReadWarning(count: scan.unreadable, deniedFolder: scan.deniedFolder)
        }
        if let reviewDenied, scan.deniedFolder?.path != reviewDenied.path {
            Text("Check access to this location, then refresh before reviewing again.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: reviewDenied.path).font(.caption).textSelection(.enabled)
            StorageReadWarning(count: 1, deniedFolder: reviewDenied)
        }
    }
}

struct AppDataScope: Sendable {
    static let protectedWarning = "Another installation is present or its location could not be verified. Leave the associated data in place."
    let bundleID: String
    let selectedBundle: URL?
    private let reviewedBundle: InventoryItem?

    init(bundleID: String, selectedBundle: URL?) {
        self.bundleID = bundleID
        self.selectedBundle = selectedBundle?.standardizedFileURL
        reviewedBundle = selectedBundle.flatMap { InventoryItem(url: $0, directory: true) }
    }

    func verifySelection(ownID: String? = Bundle.main.bundleIdentifier) throws {
        guard CleanupCandidate.validBundleID(bundleID), ownID?.caseInsensitiveCompare(bundleID) != .orderedSame else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Use a bundle with a valid identifier other than Naveway’s."
            ])
        }
        guard let selectedBundle else { return }
        let plist = selectedBundle.appendingPathComponent("Contents/Info.plist")
        guard let reviewedBundle, selectedBundle.pathExtension.lowercased() == "app",
              (try? reviewedBundle.verify(in: selectedBundle.deletingLastPathComponent(), directory: true, unchanged: true)) != nil,
              InventoryItem.physicalSystemPath(plist.resolvingSymlinksInPath()).path == InventoryItem.physicalSystemPath(plist).path,
              AppRootScan.bundleID(at: selectedBundle) == bundleID else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "The selected application changed. Choose it again to review its data."
            ])
        }
    }

    func scan(home: URL) -> AppDataScan {
        let discovery = CleanupDiscovery()
        let rows = candidates(home: home, discovery: discovery)
        return AppDataScan(candidates: rows, unreadable: discovery.unreadable, deniedFolder: discovery.firstDeniedPath)
    }

    func candidates(home: URL, discovery: CleanupDiscovery = .init()) -> [CleanupCandidate] {
        let data = CleanupCandidate.appData(bundleID: bundleID, home: home, discovery: discovery)
        guard let selectedBundle else { return data }
        let appPath = InventoryItem.physicalSystemPath(selectedBundle).pathComponents.map { $0.lowercased() }
        return data.filter {
            let path = InventoryItem.physicalSystemPath($0.item.url).pathComponents.map { $0.lowercased() }
            return !appPath.starts(with: path) && !path.starts(with: appPath)
        }
    }

    struct Protection: Sendable {
        var locations: [URL] = []
        var deniedFolder: URL?
        var unreadable = 0
    }

    func protectedInstallations(registeredURLs: [URL], searchRoots: [URL], recorded: [InstallationReceipt] = []) -> [URL] {
        protection(registeredURLs: registeredURLs, searchRoots: searchRoots, recorded: recorded).locations
    }

    func protection(_ state: ApplicationUninstall.LiveState) -> Protection {
        protection(registeredURLs: state.registered, searchRoots: state.searchRoots,
                   recorded: state.recorded, optionalMissing: state.optionalMissing)
    }

    private func protection(registeredURLs: [URL], searchRoots: [URL], recorded: [InstallationReceipt],
                            optionalMissing: Set<String>? = nil) -> Protection {
        let selected = selectedBundle?.resolvingSymlinksInPath().standardizedFileURL
        let roots = Set(searchRoots.map { $0.resolvingSymlinksInPath().standardizedFileURL })
        var blocked = Set<URL>()
        var unreadable = Set<String>()
        var denied: URL?
        func inspect(_ folders: [URL], recursive: Bool, optional: Set<String>) {
            guard !folders.isEmpty else { return }
            do {
                let scan = try AppRootScan.read(roots: folders, optionalMissing: optional, recursive: recursive)
                if denied == nil { denied = scan.firstDeniedPath }
                unreadable.formUnion(scan.incomplete)
                for copy in scan.apps[bundleID.lowercased()] ?? [] {
                    let url = URL(fileURLWithPath: copy.bundlePath)
                    guard url.path != selected?.path else { continue }
                    if let reviewedBundle, InventoryItem(url: url, directory: true)?.identity == reviewedBundle.identity { continue }
                    blocked.insert(url)
                }
            } catch {
                unreadable.formUnion(folders.map(\.path))
            }
        }
        inspect(Array(roots), recursive: true, optional: optionalMissing ?? Set(roots.map(\.path)))
        // An external bundle selection only authorizes a sibling check outside the configured roots.
        if let parent = selected?.deletingLastPathComponent(), !roots.contains(where: { $0.path == parent.path }) {
            inspect([parent], recursive: false, optional: [])
        }
        var known = Set(registeredURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL })
        for receipt in recorded where receipt.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame {
            let url = URL(fileURLWithPath: receipt.bundlePath)
            guard url.path != selected?.path else { continue }
            guard let root = InventoryItem(url: URL(fileURLWithPath: receipt.rootPath), directory: true),
                  Int64(root.device) == receipt.rootDevice, UInt64(root.inode) == receipt.rootInode else {
                blocked.insert(url)
                continue
            }
            known.insert(url)
        }
        for url in known.sorted(by: { $0.path < $1.path }) where url.path != selected?.path {
            do {
                if try AppRootScan.checkedBundleID(at: url)?.caseInsensitiveCompare(bundleID) == .orderedSame {
                    blocked.insert(url)
                }
            } catch {
                unreadable.insert(url.path)
                if denied == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                    denied = url
                }
            }
        }
        blocked.formUnion(unreadable.map { URL(fileURLWithPath: $0) })
        return Protection(locations: blocked.sorted { $0.path < $1.path }, deniedFolder: denied, unreadable: unreadable.count)
    }

    func verifyAccess(_ state: ApplicationUninstall.LiveState) throws {
        try verifySelection()
        guard protection(state).locations.isEmpty else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: Self.protectedWarning])
        }
        try CleanupCandidate.requireAppsClosed([bundleID], running: state.runningIDs)
        if let selectedBundle, state.runningPaths.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == selectedBundle.resolvingSymlinksInPath().path
        }) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Quit this application before moving it to Trash."
            ])
        }
    }

    func review(_ selected: [CleanupCandidate], home: URL, state: ApplicationUninstall.LiveState) throws -> AppDataReview {
        try verifyAccess(state)
        let known = candidates(home: home)
        let matches = selected.compactMap { entry in
            known.first { $0.id == entry.id && $0.item.matchesVersion(of: entry.item) }
        }
        guard !selected.isEmpty, Set(matches.map(\.id)).count == selected.count else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "The item or its location changed. Refresh the list before moving it to Trash."])
        }
        return try AppDataReview(items: matches.map { try ReviewedLeftover(OrphanedAppDataItem($0)) }, scope: self)
    }
}

struct CleanupPreview: View {
    enum Scope: Identifiable {
        case app(name: String, data: AppDataScope)
        case launchAgents

        var id: String {
            switch self {
            case let .app(_, data): "app:" + data.bundleID
            case .launchAgents: "launchAgents"
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case let .app(name, _): "\(name) App Data"
            case .launchAgents: "Startup Items"
            }
        }
    }

    let scope: Scope
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var protection = AppDataScope.Protection()
    @ViewState private var revision = 0
    @ViewState private var loading = true
    @ViewState private var working = false
    @ViewState private var scan: AppDataScan?
    @ViewState private var reviewDenied: URL?
    @ViewState private var review: AppDataReview?
    @ViewState private var outcome: ReviewedTrash.Result?
    @ViewState private var showingResults = false
    private var protectedInstallations: [URL] { protection.locations }
    @ViewState private var candidates: [CleanupCandidate] = []
    @ViewState private var selected: Set<URL> = []
    @ViewState private var selectionProblem: String?
    @ViewState private var summary: String?

    private var selectedItems: [CleanupCandidate] { candidates.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(scope.title).font(.title2.bold())
            switch scope {
            case let .app(_, data):
                LabeledContent("Bundle identifier", value: data.bundleID).textSelection(.enabled)
                if let bundle = data.selectedBundle {
                    LabeledContent("Application bundle", value: bundle.path).font(.callout).textSelection(.enabled)
                }
                Text("Review separately from the application. Application Support and preferences may contain your data.")
                if !protectedInstallations.isEmpty {
                    Text(LocalizedStringKey(AppDataScope.protectedWarning))
                    if let denied = protection.deniedFolder {
                        StorageReadWarning(count: protection.unreadable, deniedFolder: denied)
                    }
                    if protectedInstallations.count == 1, let location = protectedInstallations.first {
                        Text(location.path).font(.caption).textSelection(.enabled)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading) {
                                ForEach(protectedInstallations, id: \.self) { installation in
                                    Text(installation.path).font(.caption).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 64)
                    }
                }
            case .launchAgents:
                Text("Preview per-user LaunchAgent files. Use System Settings to manage login items.")
                Button("Open Login Items Settings") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            if let scan { AppDataReadWarning(scan: scan, reviewDenied: reviewDenied) }
            if loading {
                ProgressView("Checking for other installations…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selectionProblem {
                ContentUnavailableView(LocalizedStringKey(selectionProblem), systemImage: "exclamationmark.triangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if candidates.isEmpty {
                ContentUnavailableView("No accessible matching paths", systemImage: "folder")
            } else {
                List(candidates) { candidate in
                    HStack {
                        if canTrash {
                            Toggle("Select \(candidate.title(using: preferences))", isOn: Binding(
                                get: { selected.contains(candidate.id) },
                                set: { enabled in
                                    if enabled { selected.insert(candidate.id) }
                                    else { selected.remove(candidate.id) }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                        }
                        VStack(alignment: .leading) {
                            Text(candidate.title(using: preferences))
                            Text(candidate.item.url.path).font(.caption).textSelection(.enabled)
                        }
                        Spacer()
                        ItemActions(item: candidate.item, root: candidate.root, isApp: false,
                                    canTrash: canTrash, isDirectory: candidate.isDirectory,
                                    reviewForTrash: { prepare([candidate]) }, onChange: refresh)
                    }
                }
            }
            if working {
                ProgressView("Checking selected files…").controlSize(.small)
            } else if let outcome {
                HStack {
                    Text("Moved \(outcome.moved) of \(outcome.requested) selected items to Trash.")
                    Button("Cleanup Results") { showingResults = true }
                    if !outcome.receipts.isEmpty {
                        TrashRecoveryButton(receipts: outcome.receipts) { restored in
                            self.outcome?.recordRestoration(restored)
                            refresh()
                        }
                    }
                }
                if outcome.restored > 0 { Text.restoredFromTrash(outcome.restored) }
                if outcome.moved > outcome.restored { Text("You can restore these items from Trash in Finder.").foregroundStyle(.secondary) }
            }
            if let summary { Text(LocalizedStringKey(summary)).textSelection(.enabled).foregroundStyle(.secondary) }
            HStack {
                Button("Refresh") { summary = nil; refresh() }
                Spacer()
                if canTrash && !candidates.isEmpty {
                    Button("Review Selected…") { prepare(selectedItems) }.disabled(selected.isEmpty)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 610, minHeight: 350)
        .disabled(working)
        .interactiveDismissDisabled(working)
        .task(id: revision) { await load() }
        .navewaySheet(item: $review) { pending in
            AppDataConfirmation(review: pending, cancel: { review = nil }, confirm: { move(pending) })
        }
        .navewaySheet(isPresented: $showingResults) {
            if let outcome { CleanupMoveResults(result: outcome) }
        }
    }

    private var canTrash: Bool {
        if case .launchAgents = scope { return false }
        return !loading && !working && protection.locations.isEmpty
    }

    private var home: URL {
        FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
    }

    private func prepare(_ items: [CleanupCandidate]) {
        guard case let .app(_, data) = scope, canTrash, !items.isEmpty else { return }
        let state = ApplicationUninstall.LiveState.current(for: data.bundleID)
        let base = home
        working = true
        summary = nil
        reviewDenied = nil
        Task {
            defer { working = false }
            do {
                let result = try await Task.detached(priority: .utility) {
                    try data.review(items, home: base, state: state)
                }.value
                review = result
            } catch {
                refresh()
                reviewDenied = AppDataScan.deniedLocation(error)
                summary = reviewDenied == nil ? error.localizedDescription : nil
            }
        }
    }

    private func move(_ selection: AppDataReview) {
        guard case let .app(_, data) = scope, !working else { return }
        review = nil
        working = true
        Task {
            let result = await selection.move { ApplicationUninstall.LiveState.current(for: data.bundleID) }
            working = false
            outcome = result
            refresh()
        }
    }

    private func refresh() {
        reviewDenied = nil
        selected = []
        loading = true
        revision += 1
    }

    private func load() async {
        let base = home
        loading = true
        selectionProblem = nil
        scan = nil
        protection = .init()
        candidates = []
        defer { if !Task.isCancelled { loading = false } }
        switch scope {
        case let .app(_, data):
            let state = ApplicationUninstall.LiveState.current(for: data.bundleID)
            let worker = Task.detached(priority: .utility) {
                try data.verifySelection()
                return (data.protection(state), data.scan(home: base))
            }
            do {
                let (checked, items) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                protection = checked
                if !protectedInstallations.isEmpty && summary == AppDataScope.protectedWarning { summary = nil }
                scan = items
                candidates = items.candidates
            } catch {
                guard !Task.isCancelled else { return }
                summary = nil
                selectionProblem = error.localizedDescription
            }
        case .launchAgents: candidates = CleanupCandidate.launchAgents(home: base)
        }
    }
}

struct AppDataReview: Identifiable, Sendable {
    let id = UUID()
    let items: [ReviewedLeftover]
    fileprivate let scope: AppDataScope

    @MainActor
    func move(liveState: () -> ApplicationUninstall.LiveState,
              trash: (@Sendable (URL) throws -> Void)? = nil) async -> ReviewedTrash.Result {
        await ReviewedTrash.move(items, context: liveState, reviewedItem: { $0.file.item },
                                 reviewedDirectory: { $0.directory }, verify: { item, state in
            try scope.verifyAccess(state)
            try item.verifyReady()
        }, trash: trash)
    }
}

struct AppDataConfirmation: View {
    @Environment(\.locale) private var locale
    let review: AppDataReview
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(review.items.count) selected items to Trash?").font(.title2.bold())
            Text("Review each path and size. Files inside selected folders will also move to Trash.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(review.items) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(row.file.category)).font(.headline)
                    Text(verbatim: row.id.path).font(.caption).textSelection(.enabled)
                    LabeledContent("Logical file size", value: UnifiedCleanup.Measurement.formattedSize(row.logicalBytes, locale: locale, exact: true))
                    LabeledContent("Allocated storage", value: UnifiedCleanup.Measurement.formattedSize(row.allocatedBytes, locale: locale, exact: true))
                }.padding(.vertical, 4)
            }
            Text("You can restore these items from Trash in Finder.").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Move Selected to Trash", role: .destructive, action: confirm)
            }
        }
        .padding(24).frame(minWidth: 560, minHeight: 315)
    }
}
