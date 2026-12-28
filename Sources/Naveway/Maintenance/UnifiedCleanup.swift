import AppKit
import Observation
import SwiftUI

struct UnifiedCleanup: Sendable {
    enum Scope: Hashable, Sendable {
        case unified, browser(BrowserProfileCleanup), personal(PersonalStorage), sharedSystem(volume: URL)

        var title: String {
            switch self {
            case .unified: "Unified Cleanup"
            case .browser(let kind): kind.rawValue
            case .personal(let storage): storage.rawValue
            case .sharedSystem: "Shared Cache and Log Cleanup"
            }
        }
    }

    @MainActor @Observable
    final class RecoveryHistory {
        static let shared = RecoveryHistory()
        private var receiptsByScope: [Scope: [TrashRecovery.Receipt]] = [:]

        func receipts(in scope: Scope) -> [TrashRecovery.Receipt] {
            receiptsByScope[scope, default: []]
        }

        func record(_ receipts: [TrashRecovery.Receipt], in scope: Scope) {
            guard !receipts.isEmpty else { return }
            receiptsByScope[scope, default: []].append(contentsOf: receipts)
        }

        func didRestore(_ ids: Set<TrashRecovery.Receipt.ID>, in scope: Scope) -> Int {
            guard let receipts = receiptsByScope[scope] else { return 0 }
            let remaining = receipts.filter { !ids.contains($0.id) }
            receiptsByScope[scope] = remaining.isEmpty ? nil : remaining
            return receipts.count - remaining.count
        }
    }

    enum Group: String, CaseIterable, Identifiable, Sendable {
        case classified = "Classified Junk"
        case browser = "Browser Caches"
        case browserPrivacy = "Browser Privacy Data"
        case xcode = "Xcode"
        case sketch = "Sketch"
        case deviceUpdates = "Device Updates"
        case photoSyncCaches = "Photo Sync Caches"
        case downloads = "Downloads"
        case deviceBackups = "Local Device Backups"
        case systemCaches = "System Caches"
        case systemLogs = "System Logs"

        var id: Self { self }
    }

    struct Entry: Identifiable, Sendable {
        enum Source: Sendable {
            case junk(JunkFile)
            case browser(CleanupCandidate, ReviewedDirectory?)
            case photoSync(PhotoSyncCache)
            case xcodeDirectory(XcodeStorageDirectory)
            case download(DownloadedItem)
            case deviceBackup(LocalDeviceBackup)
            case sharedSystem(SharedSystemCleanupFile)
        }

        let source: Source
        let reason: String

        var item: InventoryItem {
            switch source {
            case let .junk(file): file.item
            case let .browser(candidate, _): candidate.item
            case let .photoSync(cache): cache.folder
            case let .xcodeDirectory(directory): directory.item
            case let .download(download): download.item
            case let .deviceBackup(backup): backup.directory.item
            case let .sharedSystem(file): file.item
            }
        }

        var id: URL { item.url }

        var isDirectory: Bool {
            switch source {
            case .junk, .sharedSystem: false
            case let .browser(candidate, _): candidate.isDirectory
            case .photoSync, .xcodeDirectory, .deviceBackup: true
            case let .download(download): download.directory != nil
            }
        }

        var measuredDirectory: ReviewedDirectory? {
            switch source {
            case let .browser(_, directory): directory
            case let .xcodeDirectory(directory): directory.snapshot
            case let .download(download): download.directory
            case let .deviceBackup(backup): backup.directory
            default: nil
            }
        }

        var logicalFileBytes: Decimal? {
            if case let .photoSync(cache) = source { return cache.logicalBytes }
            return isDirectory ? measuredDirectory?.logicalBytes : Decimal(item.bytes)
        }

        var measuredFileCount: Int? {
            if case let .photoSync(cache) = source { return cache.files.count }
            return measuredDirectory?.fileSizes.count
        }

        var browser: CleanupCandidate? {
            if case let .browser(candidate, _) = source { return candidate }
            return nil
        }

        @MainActor func title(using preferences: NavewayPreferences) -> String {
            if let browser { return browser.title(using: preferences) }
            if case let .deviceBackup(backup) = source { return backup.deviceName }
            return item.url.lastPathComponent
        }

        func verifyReady(running: [String], processProbe: GradleDaemonProcess.Probe,
                         xcodeBuildProbe: XcodeStorageDirectory.BuildProbe,
                         progress: DownloadedItem.ProgressFiles = .init()) throws {
            switch source {
            case let .junk(file):
                try file.verifyAppsClosed(running)
                try file.verifyReady(processProbe: processProbe, progress: progress)
                if file.blockedBundle == XcodeStorageDirectory.xcodeBundleID {
                    try XcodeStorageDirectory.requireBuildIdle(using: xcodeBuildProbe)
                }
            case let .browser(candidate, directory):
                try CleanupCandidate.requireAppsClosed(candidate.affectedBrowsers, running: running)
                try candidate.verifyReady()
                if candidate.isDirectory {
                    guard let directory, directory.item.url == candidate.id else { throw CocoaError(.fileReadUnknown) }
                    try directory.verifyReady()
                }
            case let .photoSync(cache):
                try CleanupCandidate.requireAppsClosed(["com.apple.iTunes"], running: running)
                try cache.verifyReady()
            case let .xcodeDirectory(directory):
                try directory.verifyReady(running: running, buildIsActive: xcodeBuildProbe)
            case let .download(download):
                try download.verifyReady(progress: progress)
            case let .deviceBackup(backup):
                try backup.verifyReady(running: running)
            case let .sharedSystem(file):
                try file.verifyReady(running: running)
            }
        }
    }

    @MainActor @Observable
    final class Review: Identifiable {
        struct Section: Identifiable {
            let id: Group?
            let entries: [Entry]
        }

        let id = UUID()
        let sections: [Section]
        let entries: [Entry]
        private var selected: Set<URL>

        private init(sections: [Section]) {
            self.sections = sections
            entries = sections.flatMap(\.entries)
            selected = Set(entries.map(\.id))
        }

        convenience init(entries: [Entry]) {
            self.init(sections: [Section(id: nil, entries: entries)])
        }

        convenience init(report: UnifiedCleanup, selecting ids: Set<URL>) {
            self.init(sections: Group.allCases.compactMap { group in
                guard let entries = report.groups[group]?.filter({ ids.contains($0.id) }), !entries.isEmpty else { return nil }
                return Section(id: group, entries: entries)
            })
        }

        func toggleGroup(_ group: Group) {
            guard let section = sections.first(where: { $0.id == group }) else { return }
            UnifiedCleanup.toggleGroup(section.entries, in: &selected)
        }

        func includes(_ entry: Entry) -> Bool { selected.contains(entry.id) }

        func setIncluded(_ include: Bool, for entry: Entry) {
            if !include { selected.remove(entry.id) }
            else if entries.contains(where: { $0.id == entry.id }) { selected.insert(entry.id) }
        }

        // Only the original reviewed snapshots can reach the move operation.
        var selection: [Entry] { entries.filter { includes($0) } }
    }

    struct Measurement: Equatable, Sendable {
        let count: Int
        let unmeasuredDirectories: Int
        let logicalFileBytes: Decimal

        var hasOnlyUnmeasuredFolders: Bool { count > 0 && count == unmeasuredDirectories }

        static func formattedSize(_ bytes: Decimal, locale: Locale, exact: Bool) -> String {
            guard bytes <= Decimal(Int64.max) else { return bytes.formatted(.number.locale(locale)) + " B" }
            let value = NSDecimalNumber(decimal: bytes).int64Value
            let style = ByteCountFormatStyle(style: .file, allowedUnits: value < 1000 ? .bytes : .all,
                                             spellsOutZero: false, includesActualByteCount: exact && value >= 1000)
            return value.formatted(style.locale(locale))
        }

        init(_ entries: some Sequence<Entry>) {
            var count = 0
            var directories = 0
            var bytes = Decimal.zero
            var identities: Set<InventoryItem.Identity> = []

            func include(_ identity: InventoryItem.Identity, _ size: Int64) {
                if identities.insert(identity).inserted {
                    // A signed 64-bit file size times a signed 64-bit count fits in Decimal's 38 digits.
                    bytes += Decimal(size)
                }
            }

            for entry in entries {
                count += 1
                if case let .photoSync(cache) = entry.source {
                    for file in cache.files { include(file.identity, file.bytes) }
                } else if let directory = entry.measuredDirectory {
                    for file in directory.fileSizes { include(file.identity, file.bytes) }
                } else if entry.isDirectory {
                    directories += 1
                } else {
                    include(entry.item.identity, entry.item.bytes)
                }
            }
            self.count = count
            unmeasuredDirectories = directories
            logicalFileBytes = bytes
        }
    }

    struct Overview {
        struct Comparison {
            let candidates: Measurement
            let selected: Measurement
        }

        let overall: Comparison
        let categories: [Group: Comparison]
        let selection: [Entry]
    }

    struct FinderItem: Identifiable, Sendable {
        let item: InventoryItem
        let reason: String
        var browser: CleanupCandidate? = nil
        var id: URL { item.url }
    }

    let groups: [Group: [Entry]]
    let unreadable: Int
    let limitedAppResults: Bool
    var finderItems: [FinderItem] = []
    var limitedSharedResults = false
    var firstDeniedPath: URL?

    func showsBrowserSearch(query: String) -> Bool {
        !query.isEmpty || !groups.isEmpty || !finderItems.isEmpty
    }

    func filteringBrowserItems(by query: String, title: (CleanupCandidate) -> String) -> Self {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return self }
        func matches(_ browser: CleanupCandidate?) -> Bool {
            guard let browser else { return false }
            return browser.id.path.localizedStandardContains(term) ||
                browser.category.localizedStandardContains(term) || title(browser).localizedStandardContains(term)
        }
        let visible = groups.compactMapValues { entries in
            let filtered = entries.filter { matches($0.browser) }
            return filtered.isEmpty ? nil : filtered
        }
        return Self(groups: visible, unreadable: unreadable, limitedAppResults: limitedAppResults,
                    finderItems: finderItems.filter { matches($0.browser) },
                    limitedSharedResults: limitedSharedResults, firstDeniedPath: firstDeniedPath)
    }

    static func toggleGroup(_ entries: [Entry], in selected: inout Set<URL>) {
        let ids = entries.map(\.id)
        if ids.allSatisfy(selected.contains) { selected.subtract(ids) }
        else { selected.formUnion(ids) }
    }

    func overview(selecting ids: Set<URL>) -> Overview {
        var categories: [Group: Overview.Comparison] = [:]
        var selection: [Entry] = []
        for group in Group.allCases {
            guard let entries = groups[group] else { continue }
            let selected = entries.filter { ids.contains($0.id) }
            categories[group] = .init(candidates: Measurement(entries), selected: Measurement(selected))
            selection.append(contentsOf: selected)
        }
        if categories.count == 1, let only = categories.values.first {
            return Overview(overall: only, categories: categories, selection: selection)
        }
        let allEntries = Group.allCases.lazy.flatMap { self.groups[$0, default: []] }
        return Overview(overall: .init(candidates: Measurement(allEntries), selected: Measurement(selection)),
                        categories: categories, selection: selection)
    }

    static func scan(home: URL, now: Date = Date(), userCacheRoot: URL? = nil) throws -> Self {
        let junk = try ClassifiedJunk.scan(home: home, now: now)
        var groups: [Group: [Entry]] = [:]
        var seen: Set<URL> = []
        var unreadable = junk.unreadableFolders
        var limitedAppResults = junk.limitedAppResults

        func add(_ entry: Entry, to group: Group) {
            if seen.insert(entry.id).inserted { groups[group, default: []].append(entry) }
        }

        for category in JunkCategory.allCases {
            for file in junk.groups[category, default: []] {
                try Task.checkCancellation()
                add(Entry(source: .junk(file), reason: category.rawValue), to: .classified)
            }
        }

        let caches = try BrowserProfileCleanup.caches.scan(home: home)
        unreadable += caches.unreadable
        for entry in caches.groups[.browser, default: []] { add(entry, to: .browser) }

        let applicationGroups: [(SpecialStorageArea, Group)] = [(.xcode, .xcode), (.sketch, .sketch), (.deviceUpdates, .deviceUpdates)]
        for (area, group) in applicationGroups {
            let scan = try SpecialStorageScan.run(area, home: home, now: now, includeReviewOnly: false,
                                                  userCacheRoot: userCacheRoot)
            unreadable += scan.unreadable
            limitedAppResults = limitedAppResults || scan.limited
            for entry in scan.entries {
                try Task.checkCancellation()
                if let candidate = entry.cleanupEntry { add(candidate, to: group) }
            }
        }
        do {
            if let cache = try PhotoSyncCache.scan(home: home) {
                add(Entry(source: .photoSync(cache), reason: "Legacy iPod photo sync cache"), to: .photoSyncCaches)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            unreadable += 1
        }
        return Self(groups: groups, unreadable: unreadable, limitedAppResults: limitedAppResults,
                    finderItems: junk.finderItems + caches.finderItems,
                    firstDeniedPath: junk.firstDeniedPath ?? caches.firstDeniedPath)
    }

    @MainActor
    static func move(_ entries: [Entry], running: () -> [String],
                     processProbe: @escaping GradleDaemonProcess.Probe = GradleDaemonProcess.systemProbe,
                     xcodeBuildProbe: @escaping XcodeStorageDirectory.BuildProbe = { try XcodeStorageDirectory.buildIsActive() },
                     trash: (@Sendable (URL) throws -> Void)? = nil) async -> ReviewedTrash.Result {
        await ReviewedTrash.move(entries, context: { (apps: running(), progress: DownloadedItem.ProgressFiles()) },
                                 reviewedItem: { $0.item }, reviewedDirectory: { $0.measuredDirectory }, verify: { entry, context in
            try entry.verifyReady(running: context.apps, processProbe: processProbe, xcodeBuildProbe: xcodeBuildProbe,
                                  progress: context.progress)
        }, trash: trash)
    }
}

struct UnifiedCleanupView: View {
    var scope: UnifiedCleanup.Scope = .unified
    var openFolder: @MainActor (URL, String) async throws -> Void = FinderNavigation.openFolder
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences = NavewayPreferences.shared
    private let recovery = UnifiedCleanup.RecoveryHistory.shared
    @ViewState private var revision = 0
    @ViewState private var scanResult: UnifiedCleanup?
    @ViewState private var browserQuery = ""
    @ViewState private var selected: Set<URL> = []
    @ViewState private var review: UnifiedCleanup.Review?
    @ViewState private var result: ReviewedTrash.Result?
    @ViewState private var showingResults = false
    @ViewState private var restoredCount = 0
    @ViewState private var moving = false
    @ViewState private var problem: String?
    @ViewState private var folderAccessDenied = false
    @ViewState private var showingNativeBrowserManager = false
    @ViewState private var openingFinderFolder = false
    @ViewState private var finderFolder: FinderNavigation.Folder?
    @ViewState private var finderProblem: String?

    private var personalStorage: PersonalStorage? {
        if case .personal(let storage) = scope { return storage }
        return nil
    }

    private var singleGroup: UnifiedCleanup.Group? {
        if case .browser(let kind) = scope { return kind.group }
        return personalStorage?.group
    }

    var body: some View {
        let report = scanResult?.filteringBrowserItems(by: browserQuery) { $0.title(using: preferences) }
        let overview = report?.overview(selecting: selected)
        let receipts = recovery.receipts(in: scope)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedStringKey(scope.title)).font(.title2.bold())
                Spacer()
                if let group = singleGroup,
                   let entries = report?.groups[group], let summary = overview?.categories[group] {
                    groupSelectionButton(group, entries: entries, selectedCount: summary.selected.count)
                }
            }
            switch scope {
            case .unified:
                Text("Review diagnostic reports, rotated logs and selected application caches together.")
                    .foregroundStyle(.secondary)
            case .browser(.caches):
                Text("Review browser caches by profile. Quit each browser whose files you select.")
            case .browser(.privacy):
                Text("Review history, cookies, saved tabs and site storage by profile. Removing site storage can erase offline work. Quit each selected browser before moving its data.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Manage Download Records, Passwords & Autofill…") { showingNativeBrowserManager = true }
                    .disabled(moving)
                Text("For downloads alone, use the browser’s Downloads manager. Moving a combined History database affects browsing and download records.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            default: EmptyView()
            }
            if let report, let overview {
                if case .browser = scope, scanResult?.showsBrowserSearch(query: browserQuery) == true {
                    HStack {
                        TextField("Find by browser, profile, data type or path", text: $browserQuery)
                            .textFieldStyle(.roundedBorder)
                        Button("Clear Search") { browserQuery = "" }.disabled(browserQuery.isEmpty)
                    }
                    .onChange(of: browserQuery) { selected.removeAll() }
                    .disabled(moving)
                }
                let empty = report.groups.isEmpty && report.finderItems.isEmpty
                let filtering = !browserQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if empty {
                    if filtering {
                        ContentUnavailableView("No files match these filters.", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if report.unreadable == 0 {
                        ContentUnavailableView("No matching cleanup items", systemImage: "tray")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    if !report.groups.isEmpty { measurements(overview.overall) }
                    candidateList(report, overview: overview)
                }
                if report.unreadable > 0 && personalStorage == nil {
                    if empty && !filtering, let folder = report.firstDeniedPath {
                        StorageAccessNotice(folder: folder, excluded: report.unreadable, showsPathCount: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    } else {
                        StorageReadWarning(count: report.unreadable, deniedFolder: report.firstDeniedPath)
                    }
                }
                if report.limitedAppResults {
                    Text("Showing up to 600 matching files per app rule. Refresh after cleanup to see more.")
                        .foregroundStyle(.secondary)
                }
                if report.limitedSharedResults {
                    Text("Some shared locations were only partially scanned.").foregroundStyle(.secondary)
                }
            } else if let problem {
                Text(LocalizedStringKey(problem)).foregroundStyle(.secondary)
            } else {
                ProgressView("Scanning for cleanup items…")
            }
            if let personalStorage, folderAccessDenied || (report?.unreadable ?? 0) > 0 {
                StorageAccessNotice(folder: personalStorage.folder(in: FileManager.default.homeDirectoryForCurrentUser),
                                    excluded: report?.unreadable ?? 0, downloads: personalStorage == .downloads)
                    .disabled(moving)
            }
            if moving {
                ProgressView("Moving selected items to Trash…").controlSize(.small)
            } else {
                if let result {
                    HStack {
                        Text("Moved \(result.moved) of \(result.requested) selected items to Trash.")
                        Button("View Cleanup Results…") { showingResults = true }
                    }
                }
                if restoredCount > 0 { Text.restoredFromTrash(restoredCount) }
                if !receipts.isEmpty {
                    TrashRecoveryButton(receipts: receipts) { restored in
                        restoredCount += recovery.didRestore(restored, in: scope)
                        result?.recordRestoration(restored)
                        revision += 1
                    }
                }
            }
            HStack {
                Button("Rescan") {
                    if receipts.isEmpty {
                        result = nil
                        restoredCount = 0
                    }
                    revision += 1
                }
                .disabled(moving)
                if personalStorage != nil {
                    Button("Open Folder in Finder") {
                        if let finderFolder { openFinderFolder(finderFolder) }
                    }
                    .disabled(moving || openingFinderFolder || finderFolder == nil)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(moving)
                Button("Review Selected…") {
                    guard let report, let overview, !overview.selection.isEmpty else { return }
                    review = UnifiedCleanup.Review(report: report, selecting: selected)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(overview?.selection.isEmpty != false || moving)
            }
        }
        .padding(24)
        .frame(minWidth: 670, minHeight: 480)
        .interactiveDismissDisabled(moving)
        .navewaySheet(isPresented: $showingResults) {
            if let result { CleanupMoveResults(result: result) }
        }
        .navewaySheet(isPresented: $showingNativeBrowserManager) { BrowserPrivacyManager() }
        .navewaySheet(item: $review) { pending in
            UnifiedCleanupConfirmation(review: pending, cancel: { review = nil }) { entries in
                guard review?.id == pending.id, !moving, !entries.isEmpty else { return }
                review = nil
                moving = true
                Task {
                    let outcome = await UnifiedCleanup.move(entries, running: {
                        NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
                    })
                    recovery.record(outcome.receipts, in: scope)
                    result = outcome
                    moving = false
                    revision += 1
                }
            }
        }
        .alert("The location could not be opened.", isPresented: Binding(
            get: { finderProblem != nil }, set: { if !$0 { finderProblem = nil } }
        )) {
            Button("OK") { finderProblem = nil }
        } message: {
            if let finderProblem { Text(LocalizedStringKey(finderProblem)) }
        }
        .task(id: revision) { await scan() }
    }

    private func openFinderFolder(_ folder: FinderNavigation.Folder) {
        openingFinderFolder = true
        Task {
            defer { openingFinderFolder = false }
            do { try await folder.openInFinder(using: openFolder) }
            catch { finderProblem = error.localizedDescription }
        }
    }

    private func revealInFinder(_ item: InventoryItem) {
        do { try FinderNavigation.reveal(item) }
        catch { finderProblem = error.localizedDescription }
    }

    private func candidateList(_ report: UnifiedCleanup, overview: UnifiedCleanup.Overview) -> some View {
        List {
            ForEach(UnifiedCleanup.Group.allCases) { group in
                if let entries = report.groups[group], let comparison = overview.categories[group] {
                    Section {
                        ForEach(entries) { entry in
                            HStack {
                                Toggle("Select \(entry.title(using: preferences))", isOn: Binding(
                                    get: { selected.contains(entry.id) },
                                    set: { enabled in
                                        if enabled { selected.insert(entry.id) }
                                        else { selected.remove(entry.id) }
                                    }
                                ))
                                .labelsHidden().toggleStyle(.checkbox)
                                CleanupEntryDetails(entry: entry)
                                if case .browser = scope {
                                    Menu("Actions") {
                                        Button("Show in Finder") { revealInFinder(entry.item) }
                                        Button("Move to Trash…", role: .destructive) {
                                            review = UnifiedCleanup.Review(entries: [entry])
                                        }
                                    }.fixedSize().controlSize(.small)
                                } else {
                                    Button("Show in Finder") {
                                        revealInFinder(entry.item)
                                    }.controlSize(.small)
                                }
                            }
                        }
                    } header: {
                        if group != singleGroup {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(LocalizedStringKey(group.rawValue)).font(.headline)
                                    Spacer()
                                    groupSelectionButton(group, entries: entries, selectedCount: comparison.selected.count)
                                }
                                if overview.categories.count > 1 { measurements(comparison) }
                            }
                            .textCase(nil)
                        }
                    }
                }
            }
            if !report.finderItems.isEmpty {
                Section("Review in Finder") {
                    ForEach(report.finderItems) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.browser?.title(using: preferences) ?? item.id.lastPathComponent)
                                Text(LocalizedStringKey(item.reason)).font(.caption)
                                Text(item.id.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            Button("Show in Finder") {
                                revealInFinder(item.item)
                            }.controlSize(.small)
                        }
                    }
                }
            }
        }
        .disabled(moving)
    }

    private func groupSelectionButton(_ group: UnifiedCleanup.Group, entries: [UnifiedCleanup.Entry], selectedCount: Int) -> some View {
        CleanupGroupButton(group: group, allSelected: selectedCount == entries.count) {
            UnifiedCleanup.toggleGroup(entries, in: &selected)
        }
        .disabled(moving)
    }

    private func measurements(_ comparison: UnifiedCleanup.Overview.Comparison) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent("Candidates") { CleanupMeasurement(measurement: comparison.candidates) }
            LabeledContent("Selected") { CleanupMeasurement(measurement: comparison.selected) }
        }
        .font(.caption)
    }

    private func scan() async {
        selected = []
        scanResult = nil
        problem = nil
        folderAccessDenied = false
        finderFolder = nil
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        let scope = scope
        let work = Task.detached(priority: .utility) {
            var folder: FinderNavigation.Folder?
            let result = Result<UnifiedCleanup, Error> {
                switch scope {
                case .unified: try UnifiedCleanup.scan(home: home, userCacheRoot: UserCacheDirectory.current())
                case .browser(let kind): try kind.scan(home: home)
                case .personal(let storage): try storage.scan(home: home) { folder = $0 }
                case .sharedSystem(let volume): try SharedSystemCleanupFile.scan(volume: volume)
                }
            }
            return (result, folder)
        }
        let (result, folder) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let report):
            scanResult = report
            finderFolder = folder
        case .failure(let error):
            problem = error.localizedDescription
            folderAccessDenied = (error as? CocoaError)?.code == .fileReadNoPermission
            if folderAccessDenied { finderFolder = folder }
        }
    }
}

struct StorageReadWarning: View {
    let count: Int
    let deniedFolder: URL?
    @ViewState private var showingAccess = false

    var body: some View {
        HStack {
            let warning: LocalizedStringKey = count == 1 ? "1 path could not be read" : "\(count) paths could not be read"
            Text(warning).foregroundStyle(.secondary)
            if let deniedFolder {
                Button("Check Folder Access…", systemImage: "lock") { showingAccess = true }
                    .navewayPopover(isPresented: $showingAccess) {
                        StorageAccessNotice(folder: deniedFolder, excluded: count, showsPathCount: true)
                            .padding().frame(width: 380)
                    }
            }
        }
    }
}

struct StorageAccessNotice: View {
    let folder: URL
    let excluded: Int
    var downloads = false
    var showsPathCount = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsPathCount {
                let title: LocalizedStringKey = excluded == 1 ? "1 path could not be read" : "\(excluded) paths could not be read"
                Label(title, systemImage: "lock").font(.headline)
            } else if excluded == 1 {
                Label("One item was excluded because Naveway could not read it.", systemImage: "lock")
                    .font(.headline)
            } else if excluded > 1 {
                Label("\(excluded) items were excluded because Naveway could not read them.", systemImage: "lock")
                    .font(.headline)
            }
            Group {
                if downloads && excluded == 0 {
                    Text("If access is already enabled, select Downloads in Finder and check Sharing & Permissions under Get Info.")
                } else {
                    Text("In Finder, open Get Info and check Sharing & Permissions for the affected folder. Review Naveway’s access in Privacy & Security, then rescan.")
                }
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: folder.path)
                .textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
            if downloads {
                Button("Open Files and Folders Settings") { openPrivacySettings("?Privacy_FilesAndFolders") }
            } else {
                Button("Open Privacy & Security Settings") { openPrivacySettings("") }
            }
        }
    }

    private func openPrivacySettings(_ section: String) {
        if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security" + section),
           NSWorkspace.shared.open(pane) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

struct CleanupMeasurement: View {
    let measurement: UnifiedCleanup.Measurement
    var showCount = true
    @Environment(\.locale) private var locale

    var body: some View {
        let size = UnifiedCleanup.Measurement.formattedSize(measurement.logicalFileBytes, locale: locale, exact: true)
        VStack(alignment: .leading, spacing: 2) {
            if measurement.hasOnlyUnmeasuredFolders {
                Text("Folders with unmeasured size \(measurement.unmeasuredDirectories)")
            } else {
                if showCount {
                    Text("Items \(measurement.count) · Logical size \(size)")
                } else {
                    Text("Logical size \(size)")
                }
                if measurement.unmeasuredDirectories > 0 {
                    Text("Folders with unmeasured size \(measurement.unmeasuredDirectories)")
                }
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

private struct CleanupEntryDetails: View {
    let entry: UnifiedCleanup.Entry
    var exact = false
    @Environment(\.locale) private var locale
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: entry.title(using: preferences))
                Spacer()
                if let bytes = entry.logicalFileBytes {
                    Text(verbatim: UnifiedCleanup.Measurement.formattedSize(bytes, locale: locale, exact: exact))
                        .monospacedDigit().layoutPriority(1)
                } else {
                    Text("Size not measured").foregroundStyle(.secondary)
                }
            }
            if entry.browser == nil {
                Text(LocalizedStringKey(entry.reason)).font(.caption)
            }
            if case let .deviceBackup(backup) = entry.source {
                let date = backup.date.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
                HStack(spacing: 8) {
                    Text("Backup Date \(date)")
                    Text(LocalizedStringKey(backup.encrypted ? "Encrypted" : "Unencrypted"))
                    if let version = backup.version { Text("Device OS \(version)") }
                }
                .font(.caption).foregroundStyle(.secondary).accessibilityElement(children: .combine)
            }
            if exact, let count = entry.measuredFileCount {
                Text("Entire folder · \(count) files measured").font(.caption)
            }
            Text(verbatim: entry.id.path).font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CleanupGroupButton: View {
    let group: UnifiedCleanup.Group
    let allSelected: Bool
    let action: () -> Void
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let name = preferences.text(group.rawValue)
        let title: LocalizedStringKey = allSelected ? "Deselect Group" : "Select Group"
        let label: LocalizedStringKey = allSelected ? "Deselect all in \(name)" : "Select all in \(name)"
        Button(title, action: action)
            .controlSize(.small)
            .buttonStyle(.borderless)
            .accessibilityLabel(Text(label))
    }
}

struct UnifiedCleanupConfirmation: View {
    let review: UnifiedCleanup.Review
    let cancel: () -> Void
    let confirm: ([UnifiedCleanup.Entry]) -> Void
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let selection = review.selection
        VStack(alignment: .leading, spacing: 12) {
            if selection.isEmpty {
                Text("No items selected").font(.title2.bold())
            } else {
                Text("Move \(selection.count) selected items to Trash?").font(.title2.bold())
            }
            Text("Uncheck items to keep them. You can restore moved items from Trash in Finder.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CleanupMeasurement(measurement: .init(selection), showCount: false).font(.caption)
            List {
                ForEach(review.sections) { section in
                    Section {
                        ForEach(section.entries) { entry in
                            HStack {
                                Toggle("Select \(entry.title(using: preferences))", isOn: Binding(
                                    get: { review.includes(entry) },
                                    set: { review.setIncluded($0, for: entry) }
                                ))
                                .labelsHidden().toggleStyle(.checkbox)
                                CleanupEntryDetails(entry: entry, exact: true)
                                if !review.includes(entry) {
                                    Text("Keep").font(.callout.bold()).foregroundStyle(.secondary).fixedSize()
                                }
                            }
                        }
                    } header: {
                        if let group = section.id, review.entries.count > 1 {
                            HStack {
                                Text(LocalizedStringKey(group.rawValue)).font(.headline)
                                Spacer()
                                CleanupGroupButton(group: group, allSelected: section.entries.allSatisfy(review.includes)) {
                                    review.toggleGroup(group)
                                }
                            }.textCase(nil)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Move Selected to Trash", role: .destructive) {
                    let current = review.selection
                    guard !current.isEmpty else { return }
                    confirm(current)
                }
                .disabled(selection.isEmpty)
            }
        }
        .padding(24)
        .frame(minWidth: 620, minHeight: 390)
    }
}
