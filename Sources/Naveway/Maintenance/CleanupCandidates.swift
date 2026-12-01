import AppKit
import Foundation
import ServiceManagement
import SwiftUI

struct CleanupCandidate: Identifiable {
    let item: InventoryItem
    let root: URL
    let isDirectory: Bool
    let category: String
    var sidecars: [URL] = []
    var affectedBrowsers: Set<String> = []
    var id: URL { item.id }

    static func appData(bundleID: String, home: URL) -> [Self] {
        guard validBundleID(bundleID) else { return [] }
        return candidates(in: home, specs: [
            ("Library/Caches", bundleID, "Caches", true),
            ("Library/Application Support", bundleID, "Application Support", true),
            ("Library/Preferences", bundleID + ".plist", "Preferences", false),
            ("Library/Saved Application State", bundleID + ".savedState", "Saved State", true)
        ])
    }

    static func validBundleID(_ value: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    static func browserCaches(home: URL) -> [Self] {
        let safari = candidates(in: home, specs: [
            ("Library/Caches", "com.apple.Safari", "Safari Cache", true),
            ("Library/Containers/com.apple.Safari/Data/Library/Caches", "com.apple.Safari", "Safari Container Cache", true)
        ]).map { candidate in
            var result = candidate
            result.affectedBrowsers = ["com.apple.Safari"]
            return result
        }
        return safari + BrowserProfileCleanup.candidates(home: home, caches: true)
    }

    static func browserPrivacyData(home: URL) -> [Self] {
        let safari = candidates(in: home, specs: [
            ("Library/Safari", "History.db", "Safari Local History", false),
            ("Library/Containers/com.apple.Safari/Data/Library/Cookies", "Cookies.binarycookies", "Safari Cookies", false)
        ]).map { candidate in
            var result = candidate
            result.sidecars = databaseSidecars(candidate.item.url)
            result.affectedBrowsers = ["com.apple.Safari"]
            return result
        }
        return safari + BrowserProfileCleanup.candidates(home: home, caches: false)
    }

    static func databaseSidecars(_ url: URL) -> [URL] {
        ["-wal", "-shm", "-journal"].map { URL(fileURLWithPath: url.path + $0) }
    }

    func verifyReady() throws {
        try item.verify(in: root, directory: isDirectory, unchanged: true)
        for sidecar in sidecars {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: sidecar.path)
                throw CocoaError(.fileWriteNoPermission, userInfo: [
                    NSLocalizedDescriptionKey: "A database sidecar is still present for \(category). Leave these files together."
                ])
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            }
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

    private static func candidates(in home: URL, specs: [(String, String, String, Bool)]) -> [Self] {
        specs.compactMap { folder, name, category, directory in
            let root = home.appendingPathComponent(folder).standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { return nil }
            let url = root.appendingPathComponent(name)
            guard let item = InventoryItem(url: url, directory: directory) else { return nil }
            return Self(item: item, root: root, isDirectory: directory, category: category)
        }
    }
}

struct AppDataScope {
    let bundleID: String
    let selectedBundle: URL?

    func protectedInstallations(registeredURLs: [URL], searchRoots: [URL]) -> [URL] {
        let selected = selectedBundle?.resolvingSymlinksInPath().standardizedFileURL
        var roots = searchRoots
        if let selected { roots.append(selected.deletingLastPathComponent()) }
        let paths = registeredURLs + InstalledApp.discover(in: roots).filter {
            $0.bundleID?.caseInsensitiveCompare(bundleID) == .orderedSame
        }.map(\.id)

        let selectedIdentity = selected.flatMap { InventoryItem(url: $0, directory: true)?.identity }
        var identities: Set<InventoryItem.Identity> = []
        return paths.map { $0.resolvingSymlinksInPath().standardizedFileURL }.sorted { $0.path < $1.path }.filter { url in
            guard url.path != selected?.path,
                  url.pathExtension.lowercased() == "app",
                  let item = InventoryItem(url: url, directory: true),
                  item.identity != selectedIdentity,
                  Bundle(url: url)?.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame else { return false }
            return identities.insert(item.identity).inserted
        }
    }
}

struct CleanupPreview: View {
    enum Scope: Identifiable {
        case app(name: String, data: AppDataScope)
        case browser
        case browserPrivacy
        case launchAgents

        var id: String {
            switch self {
            case let .app(_, data): "app:" + data.bundleID
            case .browser: "browser"
            case .browserPrivacy: "browserPrivacy"
            case .launchAgents: "launchAgents"
            }
        }

        var title: String {
            switch self {
            case let .app(name, _): "\(name) App Data"
            case .browser: "Browser Cache Preview"
            case .browserPrivacy: "Browser Privacy Data Preview"
            case .launchAgents: "Startup Items"
            }
        }
    }

    let scope: Scope
    @ViewState private var showingNativeBrowserManager = false
    @Environment(\.dismiss) private var dismiss
    @ViewState private var protectedInstallations: [URL] = []
    @ViewState private var candidates: [CleanupCandidate] = []
    @ViewState private var selected: Set<URL> = []
    @ViewState private var confirming = false
    @ViewState private var summary: String?

    private var selectedItems: [CleanupCandidate] { candidates.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(scope.title).font(.title2.bold())
            switch scope {
            case .app:
                Text("Review separately from the application. Application Support and preferences may contain your data.")
                if !protectedInstallations.isEmpty {
                    Text("These files are shared with another installation. You can inspect the files while the other application uses them.")
                    ForEach(protectedInstallations, id: \.self) { installation in
                        Text(installation.path).font(.caption).textSelection(.enabled)
                    }
                }
            case .browser:
                Text("Review browser caches by profile. Quit each browser whose files you select.")
            case .browserPrivacy:
                Text("Review history, cookies, saved tabs and site storage by profile. Removing site storage can erase offline work. Quit each selected browser before moving its data.")
                Button("Manage Download Records, Passwords & Autofill…") { showingNativeBrowserManager = true }
                Text("For downloads alone, use the browser’s Downloads manager. Moving a combined History database affects browsing and download records.").font(.caption).foregroundStyle(.secondary)
            case .launchAgents:
                Text("Preview per-user LaunchAgent files. Use System Settings to manage login items.")
                Button("Open Login Items Settings") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            if candidates.isEmpty {
                ContentUnavailableView("No accessible matching paths", systemImage: "folder")
            } else {
                List(candidates) { candidate in
                    HStack {
                        if canTrash {
                            Toggle("Select \(candidate.category)", isOn: Binding(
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
                            Text(candidate.category)
                            Text(candidate.item.url.path).font(.caption).textSelection(.enabled)
                        }
                        Spacer()
                        ItemActions(item: candidate.item, root: candidate.root, isApp: false,
                                    canTrash: canTrash, isDirectory: candidate.isDirectory,
                                    beforeTrash: {
                                        try requireTrashAllowed(for: candidate)
                                        try candidate.verifyReady()
                                    }, onChange: load)
                    }
                }
            }
            if let summary { Text(summary).textSelection(.enabled).foregroundStyle(.secondary) }
            HStack {
                Button("Refresh", action: load)
                Spacer()
                if canTrash {
                    Button("Review Selected…") { confirming = true }.disabled(selected.isEmpty)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 610, minHeight: 350)
        .sheet(isPresented: $showingNativeBrowserManager) { BrowserPrivacyManager() }
        .onAppear(perform: load)
        .confirmationDialog("Move \(selectedItems.count) selected items to Trash?", isPresented: $confirming) {
            Button("Move Selected to Trash", role: .destructive, action: trashSelection)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(selectedItems.map { $0.item.url.path }.joined(separator: "\n")
                 + "\n\nRestore items from Trash in Finder.")
        }
    }

    private var canTrash: Bool {
        if case .launchAgents = scope { return false }
        return protectedInstallations.isEmpty
    }

    private func relatedInstallations() -> [URL] {
        guard case let .app(_, data) = scope else { return [] }
        return data.protectedInstallations(
            registeredURLs: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: data.bundleID),
            searchRoots: InstalledApp.standardRoots
        )
    }

    private func requireTrashAllowed(for candidate: CleanupCandidate) throws {
        guard relatedInstallations().isEmpty else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "The application’s data is shared with another installation."
            ])
        }
        let bundleIDs: Set<String>
        switch scope {
        case let .app(_, data): bundleIDs = [data.bundleID]
        case .browser, .browserPrivacy: bundleIDs = candidate.affectedBrowsers
        case .launchAgents: bundleIDs = []
        }
        guard !NSWorkspace.shared.runningApplications.contains(where: {
            guard let runningID = $0.bundleIdentifier else { return false }
            let normalized = runningID.lowercased()
            return bundleIDs.contains { id in
                let base = id.lowercased()
                return normalized == base || normalized == base + ".helper" || normalized.hasPrefix(base + ".helper.")
            }
        }) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Quit the associated applications before moving their data to Trash."
            ])
        }
    }

    private func trashSelection() {
        let items = selectedItems
        do {
            for candidate in items {
                try requireTrashAllowed(for: candidate)
                try candidate.verifyReady()
            }
        } catch {
            summary = error.localizedDescription
            load()
            return
        }

        var moved = 0
        var failures: [String] = []
        for candidate in items {
            do {
                try requireTrashAllowed(for: candidate)
                try candidate.verifyReady()
                try FileManager.default.trashItem(at: candidate.item.url, resultingItemURL: nil)
                moved += 1
            } catch {
                failures.append("\(candidate.category): \(error.localizedDescription)")
            }
        }
        summary = (["Moved \(moved) of \(items.count) selected items to Trash."] + failures).joined(separator: "\n")
        load()
    }

    private func load() {
        selected = []
        protectedInstallations = relatedInstallations()
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        switch scope {
        case let .app(_, data): candidates = CleanupCandidate.appData(bundleID: data.bundleID, home: home)
        case .browser: candidates = CleanupCandidate.browserCaches(home: home)
        case .browserPrivacy: candidates = CleanupCandidate.browserPrivacyData(home: home)
        case .launchAgents: candidates = CleanupCandidate.launchAgents(home: home)
        }
    }
}
