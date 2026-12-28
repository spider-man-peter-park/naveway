import Darwin
import Foundation
import SwiftUI

enum JunkCategory: String, CaseIterable, Identifiable, Sendable {
    case diagnostics = "Diagnostic Reports"
    case rotatedLogs = "Rotated Application Logs"
    case homebrew = "Homebrew Download Cache"
    case codeExtensions = "VS Code · Cached Extension Downloads (7+ days)"
    case codeLogs = "VS Code · Dated Session Logs (14+ days)"
    case codeData = "VS Code · Compiled Code Cache (14+ days)"
    case jetBrainsLogs = "JetBrains · Rotated Diagnostic Logs (7+ days)"
    case goBuild = "Go · Compiled Build Cache (7+ days)"
    case gradleDaemonLogs = "Gradle · Daemon Logs (30+ days)"

    var id: Self { self }
}

struct JunkFile: Identifiable, Sendable {
    let item: InventoryItem
    let root: URL
    var blockedBundle: String? = nil
    var gradleDaemonPID: pid_t? = nil
    var isHomebrewDownload = false
    var appRule: JunkCategory? = nil
    var id: URL { item.id }

    @MainActor func review(in category: JunkCategory) -> UnifiedCleanup.Review {
        UnifiedCleanup.Review(entries: [.init(source: .junk(self), reason: category.rawValue)])
    }

    func verifyAppsClosed(_ ids: [String]) throws {
        if let blockedBundle {
            let app = blockedBundle.lowercased()
            let running = ids.contains {
                let id = $0.lowercased()
                return app.hasSuffix(".") ? id.hasPrefix(app) : (id == app || id.hasPrefix(app + ".helper"))
            }
            if running { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "Quit the associated app before moving this item to Trash."]) }
        }
    }

    func verifyReady(processProbe: GradleDaemonProcess.Probe = GradleDaemonProcess.systemProbe,
                     progress: DownloadedItem.ProgressFiles = .init()) throws {
        let singleLink = appRule != nil || gradleDaemonPID != nil
        try item.verify(in: root, directory: false, unchanged: true, requiresSingleLink: singleLink)
        if appRule == .codeExtensions {
            guard try AppJunkRules.matchesVSIX(item) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                    "The extension package could not be verified. Refresh the list before cleaning up."])
            }
            try item.verify(in: root, directory: false, unchanged: true, requiresSingleLink: true)
        }
        if isHomebrewDownload { try progress.check(id, scope: .homebrew) }
        if let gradleDaemonPID, !GradleDaemonProcess.isAbsent(gradleDaemonPID, using: processProbe) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "This Gradle log’s process ID is still in use or its absence could not be verified."
            ])
        }
    }
}

struct ClassifiedJunk: Sendable {
    let groups: [JunkCategory: [JunkFile]]
    let unreadableFolders: Int
    var firstDeniedPath: URL?
    var limitedAppResults = false
    var finderItems: [UnifiedCleanup.FinderItem] = []

    static func scan(home: URL, now: Date = Date()) throws -> Self {
        var groups: [JunkCategory: [JunkFile]] = [:]
        var unreadable = 0
        var firstDeniedPath: URL?
        var finderItems: [UnifiedCleanup.FinderItem] = []
        let progress = DownloadedItem.ProgressFiles()

        func contents(at root: URL) -> [URL] {
            guard root.resolvingSymlinksInPath().path == root.path else { return [] }
            do {
                let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                          options: .skipsHiddenFiles)
                return children.map { root.appendingPathComponent($0.lastPathComponent) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return []
            } catch {
                unreadable += 1
                if firstDeniedPath == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                    firstDeniedPath = root
                }
                return []
            }
        }

        func include(_ category: JunkCategory, from root: URL, named eligible: (String) -> Bool) throws {
            for url in contents(at: root) {
                try Task.checkCancellation()
                guard eligible(url.lastPathComponent.lowercased()), let item = InventoryItem(url: url) else { continue }
                let file = JunkFile(item: item, root: root, isHomebrewDownload: category == .homebrew)
                if file.isHomebrewDownload {
                    do { try file.verifyReady(progress: progress) }
                    catch is CancellationError { throw CancellationError() }
                    catch {
                        finderItems.append(.init(item: item, reason: error.localizedDescription))
                        continue
                    }
                }
                groups[category, default: []].append(file)
            }
        }

        let logs = home.appendingPathComponent("Library/Logs").standardizedFileURL
        let diagnosticReports = logs.appendingPathComponent("DiagnosticReports")
        let reportSuffixes: Set<String> = ["ips", "crash", "hang", "spin", "diag", "dpsub", "panic"]
        for directory in [diagnosticReports, diagnosticReports.appendingPathComponent("Retired")] {
            try include(.diagnostics, from: directory) { name in
                guard let suffix = name.split(separator: ".").last else { return false }
                return name.contains(".") && reportSuffixes.contains(String(suffix))
            }
        }

        try include(.rotatedLogs, from: logs, named: isRotatedLog)
        for folder in contents(at: logs) where folder.lastPathComponent != "DiagnosticReports" {
            try Task.checkCancellation()
            if InventoryItem(url: folder, directory: true) != nil {
                try include(.rotatedLogs, from: folder, named: isRotatedLog)
            }
        }

        let brewDownloads = home.appendingPathComponent("Library/Caches/Homebrew/downloads").standardizedFileURL
        try include(.homebrew, from: brewDownloads, named: isCompleteHomebrewDownload)
        let apps = try AppJunkRules.scan(home: home, now: now)
        for (category, items) in apps.groups { groups[category, default: []].append(contentsOf: items) }
        unreadable += apps.unreadable
        groups = groups.mapValues { files in
            files.sorted {
                if $0.item.bytes != $1.item.bytes { return $0.item.bytes > $1.item.bytes }
                return $0.item.url.path < $1.item.url.path
            }
        }
        return Self(groups: groups, unreadableFolders: unreadable, firstDeniedPath: firstDeniedPath ?? apps.firstDeniedPath,
                    limitedAppResults: apps.truncated,
                    finderItems: finderItems.sorted { $0.id.path < $1.id.path })
    }

    func filtered(by query: String, localize: (String) -> String) -> Self {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return self }
        var matches: [JunkCategory: [JunkFile]] = [:]
        for (category, items) in groups {
            let categoryMatch = category.rawValue.localizedStandardContains(term) ||
                localize(category.rawValue).localizedStandardContains(term)
            let visible = categoryMatch ? items : items.filter { $0.id.path.localizedStandardContains(term) }
            if !visible.isEmpty { matches[category] = visible }
        }
        let finder = finderItems.filter {
            $0.id.path.localizedStandardContains(term) || localize($0.reason).localizedStandardContains(term)
        }
        return Self(groups: matches, unreadableFolders: unreadableFolders, firstDeniedPath: firstDeniedPath,
                    limitedAppResults: limitedAppResults, finderItems: finder)
    }

    var measurement: UnifiedCleanup.Measurement {
        UnifiedCleanup.Measurement(groups.values.joined().lazy.map { .init(source: .junk($0), reason: "") })
    }

    static func isRotatedLog(_ name: String) -> Bool {
        guard let marker = name.range(of: ".log.", options: .backwards) else { return false }
        let suffix = name[marker.upperBound...]
        let rotation = suffix.hasSuffix(".gz") ? suffix.dropLast(3) : suffix
        return !rotation.isEmpty && rotation.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isCompleteHomebrewDownload(_ name: String) -> Bool {
        guard let separator = name.range(of: "--"), name.distance(from: name.startIndex, to: separator.lowerBound) == 64,
              separator.upperBound != name.endIndex else { return false }
        guard name[..<separator.lowerBound].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return false
        }
        return !DownloadedItem.ProgressFiles.Scope.homebrew.extensions.contains((name as NSString).pathExtension)
    }
}

struct ClassifiedJunkView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ViewState private var receipts: [TrashRecovery.Receipt] = []
    @ViewState private var revision = 0
    @ViewState private var report: ClassifiedJunk?
    @ViewState private var problem: String?
    @ViewState private var query = ""
    @ViewState private var review: UnifiedCleanup.Review?
    @ViewState private var moving = false
    @ViewState private var moveFailure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Classified Junk").font(.title2.bold())
            if let report {
                if report.groups.isEmpty && report.finderItems.isEmpty {
                    ContentUnavailableView("No matching junk files", systemImage: "tray")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let visible = report.filtered(by: query, localize: NavewayPreferences.shared.text)
                    let measured = visible.measurement
                    let size = UnifiedCleanup.Measurement.formattedSize(measured.logicalFileBytes, locale: locale, exact: false)
                    HStack {
                        TextField("Find by category, name or path", text: $query)
                            .textFieldStyle(.roundedBorder)
                        Button("Clear Search") { query = "" }.disabled(query.isEmpty)
                    }
                    HStack {
                        Text("Eligible files · \(measured.count) · \(size)").font(.headline)
                        if !visible.finderItems.isEmpty {
                            Text("Finder only · \(visible.finderItems.count)").foregroundStyle(.secondary)
                        }
                    }
                    if visible.groups.isEmpty && visible.finderItems.isEmpty {
                        ContentUnavailableView("No files match these filters.", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        junkList(visible)
                    }
                }
                if report.limitedAppResults { Text("Showing up to 600 matching files per app rule. Refresh after cleanup to see more.").foregroundStyle(.secondary) }
                if report.unreadableFolders > 0 {
                    StorageReadWarning(count: report.unreadableFolders, deniedFolder: report.firstDeniedPath)
                }
            } else if let problem {
                Text(LocalizedStringKey(problem))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Scanning for reports, rotated logs, and cached downloads…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("Refresh") { revision += 1 }
                if moving { ProgressView().controlSize(.small) }
                if !receipts.isEmpty {
                    TrashRecoveryButton(receipts: $receipts) { _ in revision += 1 }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 650, minHeight: 410)
        .disabled(moving)
        .interactiveDismissDisabled(moving)
        .navewaySheet(item: $review) { pending in
            UnifiedCleanupConfirmation(review: pending, cancel: { review = nil }) { entries in
                guard review?.id == pending.id, !moving, entries.count == 1 else { return }
                review = nil
                moving = true
                Task {
                    defer { moving = false }
                    let result = await UnifiedCleanup.move(entries, running: {
                        NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
                    })
                    if let failure = result.failures.first {
                        moveFailure = failure.message
                    } else if result.moved > 0 {
                        receipts.append(contentsOf: result.receipts)
                        revision += 1
                    }
                }
            }
        }
        .alert("Couldn’t move the item", isPresented: Binding(
            get: { moveFailure != nil }, set: { if !$0 { moveFailure = nil } }
        )) {
            Button("OK") { moveFailure = nil }
        } message: {
            Text(LocalizedStringKey(moveFailure ?? ""))
        }
        .task(id: revision) {
            report = nil
            problem = nil
            let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
            let scan = Task.detached(priority: .utility) { try ClassifiedJunk.scan(home: home) }
            do {
                let result = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                if !Task.isCancelled { report = result }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func junkList(_ report: ClassifiedJunk) -> some View {
        List {
            ForEach(JunkCategory.allCases) { category in
                if let files = report.groups[category] {
                    Section {
                        ForEach(files) { file in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: file.item.url.lastPathComponent)
                                        .lineLimit(1).truncationMode(.middle)
                                    let modified = Date(timeIntervalSince1970: Double(file.item.modifiedSeconds))
                                    Text("Last modified \(modified.formatted(.dateTime.year().month().day().locale(locale)))")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: file.item.url.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2).truncationMode(.middle).help(file.id.path)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                Text(verbatim: UnifiedCleanup.Measurement.formattedSize(Decimal(file.item.bytes), locale: locale, exact: false))
                                    .monospacedDigit().fixedSize()
                                ItemActions(item: file.item, root: file.root, isApp: false,
                                            reviewForTrash: { review = file.review(in: category) }, showsMenu: false) {}
                                    .buttonStyle(.bordered)
                            }
                            .accessibilityElement(children: .contain)
                        }
                    } header: {
                        Text("\(Text(LocalizedStringKey(category.rawValue))) · \(files.count)")
                    }
                }
            }
            if !report.finderItems.isEmpty {
                Section("Review in Finder") {
                    ForEach(report.finderItems) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: entry.id.lastPathComponent)
                                Text(LocalizedStringKey(entry.reason)).font(.caption)
                                Text(verbatim: entry.id.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            ItemActions(item: entry.item, root: entry.id.deletingLastPathComponent(), isApp: false,
                                        canTrash: false, showsMenu: false) {}
                        }
                    }
                }
            }
        }
    }
}
