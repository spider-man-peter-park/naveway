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
                unreadable += 1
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
                      !exclusions.contains(key),
                      InventoryItem(url: itemURL, directory: bucket.directory) != nil else {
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
        return Self(groups: groups, unreadableFolders: unreadable)
    }
}

struct OrphanedAppDataView: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var catalog: OrphanedAppDataCatalog?
    @ViewState private var problem: String?
    @ViewState private var revision = 0
    @ViewState private var search = ""

    private var shownGroups: [OrphanedAppDataGroup] {
        let groups = catalog?.groups ?? []
        return groups.filter { search.isEmpty || $0.bundleID.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Possible App Leftovers").font(.title2.bold())
            Text("These user Library paths match bundle identifiers with no installation found in known locations or Launch Services. Apps in other locations may still use the files.")
                .foregroundStyle(.secondary)
            if let catalog {
                TextField("Filter by bundle identifier", text: $search).textFieldStyle(.roundedBorder)
                if shownGroups.isEmpty {
                    ContentUnavailableView("No matching app leftovers", systemImage: "tray")
                } else {
                    List {
                        ForEach(shownGroups) { group in
                            Section(group.bundleID) {
                                ForEach(group.items) { file in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(file.category)
                                            Text(file.item.url.path).font(.caption).foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                        }
                                        Spacer()
                                        Button("Show in Finder") { reveal(file) }
                                    }
                                }
                            }
                        }
                    }
                }
                if catalog.unreadableFolders > 0 {
                    Text("\(catalog.unreadableFolders) locations could not be read.").foregroundStyle(.secondary)
                }
            } else if let problem {
                Text(problem).foregroundStyle(.secondary)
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
        .task(id: revision) { await scan() }
        .alert("Couldn’t show the file", isPresented: Binding(
            get: { problem != nil && catalog != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func scan() async {
        catalog = nil
        problem = nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        let excluded = Set([Bundle.main.bundleIdentifier].compactMap { $0 })
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let worker = Task.detached(priority: .utility) {
            let installedIDs = Set(InstalledApp.discover().compactMap(\.bundleID))
            return try OrphanedAppDataCatalog.scan(home: home, installedIDs: installedIDs.union(runningIDs), excludedIDs: excluded)
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            var groups: [OrphanedAppDataGroup] = []
            for group in result.groups {
                try Task.checkCancellation()
                let locations = ([group.bundleID] + group.alternateBundleIDs).flatMap {
                    NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0)
                }
                if !group.hasRegisteredInstallation(locations) { groups.append(group) }
                await Task.yield()
            }
            if !Task.isCancelled { catalog = OrphanedAppDataCatalog(groups: groups, unreadableFolders: result.unreadableFolders) }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func reveal(_ file: OrphanedAppDataItem) {
        do {
            try file.item.verify(in: file.root, directory: file.isDirectory)
            NSWorkspace.shared.activateFileViewerSelecting([file.item.url])
        } catch {
            problem = error.localizedDescription
        }
    }
}
