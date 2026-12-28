import AppKit
import Foundation
import SwiftUI

struct OrphanedAppDataItem: Identifiable, Sendable {
    let item: InventoryItem
    let root: URL
    let isDirectory: Bool
    let category: String

    var id: URL { item.id }

    init(_ candidate: CleanupCandidate) {
        item = candidate.item
        root = candidate.root
        isDirectory = candidate.isDirectory
        category = candidate.category
    }
}

struct OrphanedAppDataGroup: Identifiable, Sendable {
    let bundleID: String
    let items: [OrphanedAppDataItem]
    var alternateBundleIDs: [String] = []

    var id: String { bundleID.lowercased() }

    func hasRegisteredInstallation(_ locations: [URL]) -> Bool {
        !AppDataScope(bundleID: bundleID, selectedBundle: nil)
            .protectedInstallations(registeredURLs: locations, searchRoots: []).isEmpty
    }
}

struct OrphanedAppDataCatalog: Sendable {
    let groups: [OrphanedAppDataGroup]
    let unreadableFolders: Int
    var firstDeniedPath: URL?

    static func scan(home: URL, installedIDs: Set<String>, excludedIDs: Set<String> = []) throws -> Self {
        let exclusions = Set((installedIDs.union(excludedIDs)).map { $0.lowercased() })
        let home = home.resolvingSymlinksInPath().standardizedFileURL
        let buckets: [(path: String, suffix: String, directory: Bool)] = [
            ("Library/Caches", "", true),
            ("Library/Application Support", "", true),
            ("Library/Preferences", ".plist", false),
            ("Library/Saved Application State", ".savedState", true)
        ]
        var unreadable = 0
        var firstDeniedPath: URL?
        func failed(_ folder: URL, _ error: Error) {
            unreadable += 1
            if firstDeniedPath == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                firstDeniedPath = folder
            }
        }
        var spellings: [String: Set<String>] = [:]
        var observedPaths: Set<String> = []
        for bucket in buckets {
            try Task.checkCancellation()
            let root = home.appendingPathComponent(bucket.path).standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { continue }
            let paths: [URL]
            do {
                paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                    options: .skipsHiddenFiles)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                failed(root, error)
                continue
            }
            for path in paths {
                try Task.checkCancellation()
                let name = path.lastPathComponent
                guard name.hasSuffix(bucket.suffix) else { continue }
                let identifier = String(name.dropLast(bucket.suffix.count))
                let key = identifier.lowercased()
                let itemURL = root.appendingPathComponent(name)
                guard CleanupCandidate.validBundleID(identifier),
                      !key.hasPrefix("com.apple."), !key.hasPrefix("group."),
                      !exclusions.contains(key) else { continue }
                do {
                    guard let item = try InventoryItem(checking: itemURL, directory: bucket.directory) else { continue }
                    try item.verifyReadable()
                } catch {
                    failed(bucket.directory ? itemURL : root, error)
                    continue
                }
                spellings[key, default: []].insert(identifier)
                observedPaths.insert(itemURL.path)
            }
        }

        let groups = try spellings.keys.sorted().compactMap { key -> OrphanedAppDataGroup? in
            try Task.checkCancellation()
            let names = spellings[key, default: []].sorted()
            guard let bundleID = names.first else { return nil }
            var identities: Set<InventoryItem.Identity> = []
            let items = names.flatMap { CleanupCandidate.appData(bundleID: $0, home: home) }
                .filter { observedPaths.contains($0.item.url.path) && identities.insert($0.item.identity).inserted }
                .map(OrphanedAppDataItem.init)
            guard !items.isEmpty else { return nil }
            return OrphanedAppDataGroup(bundleID: bundleID, items: items, alternateBundleIDs: Array(names.dropFirst()))
        }
        return Self(groups: groups, unreadableFolders: unreadable, firstDeniedPath: firstDeniedPath)
    }
}

struct LeftoverReviewFilter: Identifiable, Equatable, Sendable {
    let bundleIDs: Set<String>
    var id: Set<String> { bundleIDs }
    var display: String { bundleIDs.sorted().joined(separator: ", ") }

    init(_ identifiers: [String] = []) {
        bundleIDs = Set(identifiers.filter(CleanupCandidate.validBundleID).map { $0.lowercased() }
            .filter { !$0.hasPrefix("com.apple.") && !$0.hasPrefix("group.") })
    }

    func matches(_ group: OrphanedAppDataGroup, search: String) -> Bool {
        (bundleIDs.isEmpty || bundleIDs.contains(group.id))
            && (search.isEmpty || group.bundleID.localizedCaseInsensitiveContains(search))
    }
}

struct LeftoverReadWarning: View {
    let catalog: OrphanedAppDataCatalog
    let installations: AppRootScan

    var body: some View {
        let count = catalog.unreadableFolders + installations.incomplete.count
        if count > 0 {
            VStack(alignment: .leading, spacing: 6) {
                if !installations.incomplete.isEmpty {
                    Label("Some installation folders could not be verified. Cleanup stays unavailable until a complete scan.",
                          systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                StorageReadWarning(count: count, deniedFolder: installations.firstDeniedPath ?? catalog.firstDeniedPath)
            }
        }
    }
}

struct OrphanedAppDataView: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var catalog: OrphanedAppDataCatalog?
    @ViewState private var problem: String?
    @ViewState private var revision = 0
    @ViewState private var search = ""
    @ViewState var filter = LeftoverReviewFilter()
    @ObservedObject private var tracker = AppFootprintTracker.shared
    @ViewState private var installations = AppRootScan()
    @ViewState private var selected: Review?

    private struct Review: Identifiable {
        let group: OrphanedAppDataGroup
        let file: OrphanedAppDataItem
        var id: URL { file.id }
    }

    private var shownGroups: [OrphanedAppDataGroup] {
        let groups = catalog?.groups ?? []
        return groups.filter { filter.matches($0, search: search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Possible App Leftovers").font(.title2.bold())
            Text("These user Library paths match bundle identifiers with no installation found in known locations or Launch Services. Apps in other locations may still use the files.")
                .foregroundStyle(.secondary)
            TrackedLeftoverControls(tracker: tracker)
            if !filter.bundleIDs.isEmpty {
                HStack {
                    Text("Removed apps ready for leftover review: \(filter.display)")
                        .lineLimit(2).help(filter.display)
                    Spacer()
                    Button("Show All") {
                        filter = LeftoverReviewFilter()
                        search = ""
                    }
                }
            }
            if let catalog {
                TextField("Filter by bundle identifier", text: $search).textFieldStyle(.roundedBorder)
                if shownGroups.isEmpty {
                    ContentUnavailableView("No matching app leftovers", systemImage: "tray")
                } else {
                    List {
                        ForEach(shownGroups) { group in
                            Section {
                                let status = tracker.history.status(for: group.id, scan: installations,
                                                                   registered: [], running: [])
                                Text(LocalizedStringKey(status == .removed ? "Previously recorded installation is missing." :
                                     status == .incomplete ? "Installation folders unavailable. Review in Finder." :
                                     "No recorded installation. Review in Finder.")).font(.caption).foregroundStyle(.secondary)
                                ForEach(group.items) { file in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(LocalizedStringKey(file.category))
                                            Text(file.item.url.path).font(.caption).foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                        }
                                        Spacer()
                                        if status == .removed {
                                            Button("Review Cleanup…") { selected = Review(group: group, file: file) }
                                        }
                                        Button("Show in Finder") { reveal(file) }
                                    }
                                }
                            } header: { Text(group.bundleID) }
                        }
                    }
                }
                LeftoverReadWarning(catalog: catalog, installations: installations)
            } else if let problem {
                Text(LocalizedStringKey(problem)).foregroundStyle(.secondary)
            } else {
                ProgressView("Checking app data and known installations…")
            }
            HStack {
                Button("Refresh") { revision += 1 }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 680, minHeight: 420)
        .navewaySheet(item: $selected) { selection in
            TrackedLeftoverReview(group: selection.group, file: selection.file) { revision += 1 }
        }
        .onChange(of: tracker.revision) { revision += 1 }
        .task(id: revision) { await scan() }
        .alert("Couldn’t show the file", isPresented: Binding(
            get: { problem != nil && catalog != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("OK") { problem = nil }
        } message: { Text(LocalizedStringKey(problem ?? "")) }
    }

    private func scan() async {
        catalog = nil
        problem = nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        let excluded = Set([Bundle.main.bundleIdentifier].compactMap { $0 })
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let history = tracker.history
        let worker = Task.detached(priority: .utility) {
            let roots = try AppRootScan.read(roots: history.roots, optionalMissing: history.optionalRootPaths)
            let catalog = try OrphanedAppDataCatalog.scan(home: home, installedIDs: Set(roots.apps.keys).union(runningIDs), excludedIDs: excluded)
            return (catalog, roots)
        }
        do {
            let (result, roots) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            var groups: [OrphanedAppDataGroup] = []
            for group in result.groups {
                try Task.checkCancellation()
                let locations = ([group.bundleID] + group.alternateBundleIDs).flatMap {
                    NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0)
                }
                if !group.hasRegisteredInstallation(locations) { groups.append(group) }
                await Task.yield()
            }
            if !Task.isCancelled {
                installations = roots
                catalog = OrphanedAppDataCatalog(groups: groups, unreadableFolders: result.unreadableFolders,
                                                firstDeniedPath: result.firstDeniedPath)
            }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func reveal(_ file: OrphanedAppDataItem) {
        do {
            try file.item.verify(in: file.root, directory: file.isDirectory)
            try FinderNavigation.reveal(file.item)
        } catch {
            problem = "Naveway could not verify this item. Refresh the list before showing it in Finder."
        }
    }
}
