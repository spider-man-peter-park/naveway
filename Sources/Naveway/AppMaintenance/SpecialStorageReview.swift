import AppKit
import SwiftUI

enum SpecialStorageArea: String, CaseIterable, Identifiable {
    case xcode = "Xcode", mail = "Mail", sketch = "Sketch", dingTalk = "DingTalk", deviceUpdates = "Device Updates"
    var id: Self { self }
    var bundleID: String {
        switch self {
        case .xcode: XcodeStorageDirectory.xcodeBundleID
        case .mail: "com.apple.mail"
        case .sketch: "com.bohemiancoding.sketch3"
        case .dingTalk: "com.alibaba.DingTalkMac"
        case .deviceUpdates: "com.apple.iTunes"
        }
    }
}

struct SpecialStorageEntry: Identifiable {
    let area: SpecialStorageArea
    let item: InventoryItem
    let root: URL
    let category: String
    let directory: Bool
    let allowsTrash: Bool
    var xcodeDirectory: XcodeStorageDirectory? = nil
    var id: URL { item.url }

    // Keep the app check tied to the snapshot, even after changing tabs.
    var cleanupEntry: UnifiedCleanup.Entry? {
        guard allowsTrash else { return nil }
        if let xcodeDirectory { return .init(source: .xcodeDirectory(xcodeDirectory), reason: category) }
        guard !directory else { return nil }
        let file = JunkFile(item: item, root: root, blockedBundle: area.bundleID)
        return .init(source: .junk(file), reason: category)
    }
}

struct SpecialStorageScan {
    var entries: [SpecialStorageEntry] = []
    var unreadable = 0
    var limited = false
    private(set) var firstUnreadable: URL?

    private mutating func recordFailure(at path: URL) {
        unreadable += 1
        if firstUnreadable == nil { firstUnreadable = path }
    }

    static func run(_ area: SpecialStorageArea, home: URL, now: Date = Date(), includeReviewOnly: Bool = true,
                    userCacheRoot: URL? = nil) throws -> Self {
        var result = Self()
        let files = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        func walk(_ relative: String, in base: URL? = nil, maximumEntries: Int? = nil,
                  options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants],
                  visit: (URL, [String], Bool, URL) throws -> Bool) throws {
            let root = (base ?? home).appendingPathComponent(relative).standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { return }
            do { _ = try root.resourceValues(forKeys: [.isDirectoryKey]) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return }
            catch { result.recordFailure(at: root); return }
            guard let walker = files.enumerator(at: root, includingPropertiesForKeys: keys,
                options: options, errorHandler: { url, _ in result.recordFailure(at: url); return true })
            else { result.recordFailure(at: root); return }
            let startingCount = result.entries.count
            for case let url as URL in walker {
                try Task.checkCancellation()
                if let maximumEntries, result.entries.count - startingCount >= maximumEntries {
                    result.limited = true
                    break
                }
                guard let attributes = try? url.resourceValues(forKeys: Set(keys)) else { result.recordFailure(at: url); continue }
                // Foundation does not descend into links. Skipping descendants on a link can prune the next directory.
                guard attributes.isSymbolicLink != true else { continue }
                // FileManager can return /var for a /private/var root. Keep the verified path and its components together.
                let canonical = url.resolvingSymlinksInPath().standardizedFileURL
                guard canonical.pathComponents.starts(with: root.pathComponents) else {
                    if attributes.isDirectory == true { walker.skipDescendants() }
                    continue
                }
                let parts = Array(canonical.pathComponents.dropFirst(root.pathComponents.count))
                if try !visit(canonical, parts, attributes.isDirectory == true, root), attributes.isDirectory == true {
                    walker.skipDescendants()
                }
            }
        }
        func add(_ url: URL, root: URL, _ category: String, directory: Bool = false, trash: Bool = false, days: Int = 0) {
            guard trash || includeReviewOnly else { return }
            do {
                guard let item = try InventoryItem(checking: url, directory: directory),
                      days == 0 || item.modifiedTime < now.timeIntervalSince1970 - Double(days) * 86400 else { return }
                result.entries.append(SpecialStorageEntry(area: area, item: item, root: root, category: category,
                                                          directory: directory, allowsTrash: trash))
            } catch { result.recordFailure(at: url) }
        }
        func addReviewDirectory(_ relative: String, _ category: String) {
            guard includeReviewOnly else { return }
            let url = home.appendingPathComponent(relative, isDirectory: true).standardizedFileURL
            guard url.resolvingSymlinksInPath().path == url.path else { return }
            add(url, root: url.deletingLastPathComponent(), category, directory: true)
        }
        func addXcodeDirectory(_ url: URL, root: URL, _ category: String, productID: String? = nil) throws {
            guard url.resolvingSymlinksInPath().path == url.path else { return }
            do {
                if let directory = try XcodeStorageDirectory.scan(url, in: root, productID: productID) {
                    result.entries.append(.init(area: area, item: directory.item, root: root, category: category, directory: true,
                                                allowsTrash: true, xcodeDirectory: directory))
                    return
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.recordFailure(at: url) }
            add(url, root: root, category, directory: true)
        }
        let containerCache = "Library/Containers/\(area.bundleID)/Data/Library/Caches/\(area.bundleID)"
        switch area {
        case .xcode:
            try walk("Library/Developer/Xcode/DerivedData") { url, parts, directory, root in
                guard parts.first != "ModuleCache.noindex" else { return false }
                guard parts.count > 1 else { return directory }
                if parts.count == 2 && parts[1] == "Logs" { return directory }
                if parts[1] == "Logs" {
                    if !directory, url.pathExtension == "xcactivitylog" { add(url, root: root, "Build activity log", trash: true, days: 7) }
                    return true
                }
                if parts[1] == "Build", parts.count >= 3, parts[2] == "Products" {
                    if directory, url.pathExtension.lowercased() == "app" {
                        if let identifier = XcodeStorageDirectory.buildProductID(at: url) {
                            try addXcodeDirectory(url, root: root, "Xcode Built Application", productID: identifier)
                        }
                        return false
                    }
                    return directory && parts.count < 6
                }
                guard parts[1] == "Build", parts.count == 2 || parts[2] == "Intermediates.noindex" else { return false }
                if !directory, ["o", "dia", "pcm"].contains(url.pathExtension) { add(url, root: root, "Build intermediate", trash: true, days: 7) }
                return true
            }
            let cacheOptions: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
            try walk("Library/Developer/Xcode/DerivedData/ModuleCache.noindex", maximumEntries: 600,
                     options: cacheOptions) { url, parts, directory, root in
                if directory {
                    return parts.count == 1 && (1...32).contains(parts[0].utf8.count)
                        && parts[0].utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
                }
                if parts.count == 2, url.pathExtension.lowercased() == "pcm" {
                    add(url, root: root, "Compiled module cache (7+ days)", trash: true, days: 7)
                }
                return false
            }
            for folder in ["iOS Device Logs", "DeviceLogs"] {
                try walk("Library/Developer/Xcode/" + folder, maximumEntries: 600, options: cacheOptions) {
                    url, parts, directory, root in
                    if directory { return parts.count < 3 }
                    if ["ips", "crash"].contains(url.pathExtension.lowercased()) {
                        add(url, root: root, "Device diagnostic report (30+ days)", trash: true, days: 30)
                    }
                    return false
                }
            }
            for (relative, category) in [("Library/Caches/com.apple.dt.Xcode", "Xcode Application Cache"),
                                         ("Library/Developer/Xcode/DocumentationCache", "Xcode Documentation Cache"),
                                         (containerCache, "Xcode Container Cache")] {
                let root = home.appendingPathComponent(relative, isDirectory: true).standardizedFileURL
                try addXcodeDirectory(root, root: root.deletingLastPathComponent(), category)
            }
            if let cache = UserCacheDirectory.applicationCache(area.bundleID, in: userCacheRoot) {
                try addXcodeDirectory(cache, root: cache.deletingLastPathComponent(), "Xcode User Cache")
            }
            for (support, category) in [("iOS DeviceSupport", "iOS Device Symbols"), ("macOS DeviceSupport", "macOS Device Symbols")] {
                try walk("Library/Developer/Xcode/" + support, maximumEntries: 600, options: cacheOptions) {
                    url, parts, directory, root in
                    if parts.count == 1, directory, let symbols = XcodeStorageDirectory.deviceSymbols(in: url) {
                        try addXcodeDirectory(symbols, root: root, category)
                    }
                    return false
                }
            }
            if includeReviewOnly {
                try walk("Library/Developer/Xcode/Archives") { url, parts, directory, root in
                    if directory, url.pathExtension == "xcarchive" {
                        add(url, root: root, "Distribution archive · review in Xcode Organizer", directory: true)
                        return false
                    }
                    return parts.count < 2
                }
            }
        case .mail:
            try walk("Library/Containers/com.apple.mail/Data/Library/Mail Downloads") { url, _, directory, root in
                if !directory { add(url, root: root, "Downloaded attachment copy", trash: true) }
                return true
            }
            if includeReviewOnly {
                // Mailbox packages are traversed only for the read-only attachment list.
                try walk("Library/Mail", options: .skipsHiddenFiles) { url, parts, directory, root in
                    guard let version = parts.first, version.first == "V", version.count > 1,
                          version.dropFirst().utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
                    if ["MailData", "Messages", "Attachments"].contains(url.lastPathComponent), parts.count < 3 { return false }
                    if directory, url.lastPathComponent == "Messages" { return false }
                    if !directory, parts.dropLast().contains("Attachments"), parts.contains(where: { $0.hasSuffix(".mbox") }) {
                        add(url, root: root, "Mailbox attachment · manage the message in Mail")
                    }
                    return true
                }
            }
        case .sketch:
            let id = area.bundleID
            func addSketchCache(_ relative: String, in base: URL? = nil, _ category: String, days: Int = 0) throws {
                try walk(relative, in: base) { url, parts, directory, root in
                    guard !parts.contains(where: { $0.lowercased().hasSuffix(".sketch") }) else { return false }
                    if !directory { add(url, root: root, category, trash: true, days: days) }
                    return true
                }
            }
            try addSketchCache("Library/Caches/" + id, "Sketch cache", days: 7)
            try addSketchCache(containerCache, "Sketch Container Cache")
            if let cache = UserCacheDirectory.applicationCache(id, in: userCacheRoot) {
                try addSketchCache(id, in: cache.deletingLastPathComponent(), "Sketch User Cache")
            }
            try walk("Library/Logs/" + id) { url, parts, directory, root in
                guard !parts.contains(where: { $0.lowercased().hasSuffix(".sketch") }) else { return false }
                if !directory, url.pathExtension.lowercased() == "log" { add(url, root: root, "Sketch log", trash: true, days: 7) }
                return true
            }
            let support = home.appendingPathComponent("Library/Application Support/" + id)
            if support.resolvingSymlinksInPath().path == support.standardizedFileURL.path {
                add(support.appendingPathComponent("crash.log"), root: support, "Sketch crash log", trash: true, days: 7)
            }
        case .dingTalk:
            addReviewDirectory("Library/Caches/" + area.bundleID, "DingTalk Cache")
        case .deviceUpdates:
            let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
            try walk("Library/iTunes", maximumEntries: 600, options: options) { url, _, directory, root in
                if directory { return !["backup", "backups", "mobilesync"].contains(url.lastPathComponent.lowercased()) }
                guard url.pathExtension.lowercased() == "ipsw", let item = InventoryItem(url: url) else { return false }
                do {
                    guard try DeviceUpdateArchive.matches(item) else { return false }
                    try item.verify(in: root, directory: false, unchanged: true)
                    result.entries.append(SpecialStorageEntry(area: area, item: item, root: root, category: "Downloaded device firmware",
                                                              directory: false, allowsTrash: true))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result.recordFailure(at: url)
                }
                return false
            }
        }
        result.entries.sort { $0.item.url.path.localizedStandardCompare($1.item.url.path) == .orderedAscending }
        return result
    }
}

struct SpecialStorageList: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Show All", eligible = "Eligible for Cleanup", finder = "Review in Finder"
        var id: Self { self }

        func matches(_ entry: SpecialStorageEntry, search: String) -> Bool {
            if self == .eligible && entry.cleanupEntry == nil { return false }
            if self == .finder && entry.cleanupEntry != nil { return false }
            return search.isEmpty || entry.id.path.localizedCaseInsensitiveContains(search)
        }
    }

    struct VisibleItems {
        let rows: [SpecialStorageEntry]
        let candidates: [UnifiedCleanup.Entry]
        let selection: [UnifiedCleanup.Entry]

        init(_ entries: [SpecialStorageEntry], filter: Filter, query: String, selected: Set<URL>) {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            rows = entries.filter { filter.matches($0, search: search) }
            candidates = rows.compactMap(\.cleanupEntry)
            selection = candidates.filter { selected.contains($0.id) }
        }
    }

    let entries: [SpecialStorageEntry]
    let review: ([UnifiedCleanup.Entry]) -> Void
    @Environment(\.locale) private var locale
    @ViewState private var filter = Filter.all
    @ViewState private var query = ""
    @ViewState private var selected = Set<URL>()

    var body: some View {
        let visible = VisibleItems(entries, filter: filter, query: query, selected: selected)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Find by name or path", text: $query).textFieldStyle(.roundedBorder)
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if !visible.candidates.isEmpty {
                HStack {
                    let all = visible.selection.count == visible.candidates.count
                    Button {
                        UnifiedCleanup.toggleGroup(visible.candidates, in: &selected)
                    } label: {
                        if all { Text("Clear Selection") } else { Text("Select Visible Eligible Items") }
                    }
                    if !visible.selection.isEmpty {
                        CleanupMeasurement(measurement: .init(visible.selection)).font(.caption)
                    }
                    Spacer()
                    Button("Review Selected…") { review(visible.selection) }
                        .disabled(visible.selection.isEmpty)
                }
                .controlSize(.small)
            }
            List(visible.rows) { entry in
                HStack(spacing: 12) {
                    if entry.cleanupEntry != nil {
                        Toggle("Select \(entry.id.lastPathComponent)", isOn: Binding(
                            get: { selected.contains(entry.id) },
                            set: { if $0 { selected.insert(entry.id) } else { selected.remove(entry.id) } }
                        ))
                        .labelsHidden().toggleStyle(.checkbox)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: entry.id.lastPathComponent).fontWeight(.medium)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let bytes = entry.xcodeDirectory?.logicalBytes ?? (entry.directory ? nil : Decimal(entry.item.bytes)) {
                                Text(verbatim: UnifiedCleanup.Measurement.formattedSize(bytes, locale: locale, exact: false))
                                    .monospacedDigit().fixedSize()
                            }
                        }
                        Text(LocalizedStringKey(entry.category)).font(.caption)
                        Text(verbatim: entry.id.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(entry.id.path)
                    }
                    VStack(alignment: .trailing, spacing: 5) {
                        ItemActions(item: entry.item, root: entry.root, isApp: false,
                                    canTrash: false, isDirectory: entry.directory, showsMenu: false) {}
                        if let candidate = entry.cleanupEntry {
                            if visible.selection.isEmpty {
                                Button("Review for Trash…") { review([candidate]) }
                            }
                        } else {
                            Label("Review only", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .controlSize(.small).fixedSize()
                }
                .padding(.vertical, 4)
            }
            .onChange(of: visible.candidates.map(\.id)) { _, visibleIDs in
                selected.formIntersection(visibleIDs)
            }
            .frame(minHeight: 125)
            .overlay { if visible.rows.isEmpty { Text("No matching items").foregroundStyle(.secondary) } }
        }
    }
}

struct SpecialStorageReview: View {
    var home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
    var userCacheRoot = UserCacheDirectory.current()
    @Environment(\.dismiss) private var dismiss
    @ViewState private var area = SpecialStorageArea.xcode
    @ViewState private var scan: SpecialStorageScan?
    @ViewState private var revision = 0
    @ViewState private var issue: String?
    @ViewState private var reviewingSketchVersions = false
    @ViewState private var review: UnifiedCleanup.Review?
    @ViewState private var receipts: [TrashRecovery.Receipt] = []
    @ViewState private var result: ReviewedTrash.Result?
    @ViewState private var showingResults = false
    @ViewState private var moving = false
    @ViewState private var message: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Application Storage").font(.title2.bold())
                Spacer()
                if area == .sketch {
                    Button("Review Document Versions…", systemImage: "clock.arrow.circlepath") {
                        reviewingSketchVersions = true
                    }
                }
            }
            .frame(minHeight: 24)
            Picker("Application", selection: $area) {
                ForEach(SpecialStorageArea.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: area) { _, _ in
                message = nil
                result = nil
                scan = nil
                revision += 1
            }
            if let scan {
                if !scan.entries.isEmpty {
                    SpecialStorageList(entries: scan.entries) { entries in
                        guard !entries.isEmpty else { return }
                        review = UnifiedCleanup.Review(entries: entries)
                    }
                    .id(revision)
                } else if scan.unreadable == 0 {
                    ContentUnavailableView("No matching items", systemImage: "tray")
                }
                if let folder = scan.firstUnreadable {
                    StorageAccessNotice(folder: folder, excluded: scan.unreadable, showsPathCount: true)
                    if scan.entries.isEmpty { Spacer() }
                }
                if scan.limited {
                    Text("Showing up to 600 matching files per app rule. Refresh after cleanup to see more.")
                        .foregroundStyle(.secondary)
                }
            } else if let issue {
                Text(LocalizedStringKey(issue)).textSelection(.enabled)
                Spacer()
            } else {
                ProgressView("Reading selected application storage…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if moving {
                ProgressView("Moving selected items to Trash…").controlSize(.small)
            } else if let result, result.requested > 1 {
                HStack {
                    Text("Moved \(result.moved) of \(result.requested) selected items to Trash.")
                    Button("View Cleanup Results…") { showingResults = true }
                }
            }
            if !moving, let message {
                Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Button("Refresh") { message = nil; revision += 1 }
                if !receipts.isEmpty {
                    TrashRecoveryButton(receipts: $receipts) { restored in
                        result?.recordRestoration(restored)
                        message = restored.count == 1 ? "Restored 1 item from Trash." : "Restored \(restored.count) items from Trash."
                        revision += 1
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(minWidth: 650, minHeight: 450)
        .disabled(moving)
        .interactiveDismissDisabled(moving)
        .navewaySheet(isPresented: $reviewingSketchVersions) { SketchDocumentVersionsView() }
        .navewaySheet(isPresented: $showingResults) {
            if let result { CleanupMoveResults(result: result) }
        }
        .navewaySheet(item: $review) { pending in
            UnifiedCleanupConfirmation(review: pending, cancel: { review = nil }) { entries in
                review = nil
                guard !entries.isEmpty else { return }
                moving = true
                Task { await move(entries) }
            }
        }
        .task(id: revision) {
            scan = nil
            issue = nil
            let selection = area, root = home, cache = userCacheRoot
            let work = Task.detached(priority: .utility) {
                try SpecialStorageScan.run(selection, home: root, userCacheRoot: cache)
            }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { scan = result }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func move(_ entries: [UnifiedCleanup.Entry]) async {
        defer { moving = false }
        let result = await UnifiedCleanup.move(entries, running: {
            NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        })
        self.result = result
        receipts.append(contentsOf: result.receipts)
        if result.requested > 1 {
            message = nil
        } else if let failure = result.failures.first {
            message = LocalizedStringKey(failure.message)
        } else if result.moved == 1 {
            message = result.receipts.isEmpty ? "You can restore these items from Trash in Finder." : "This item was moved to Trash."
        } else {
            message = "Cancelled."
        }
        revision += 1
    }
}
