import AppKit
import SwiftUI

struct ApplicationUninstall: Sendable {
    enum Entry: Identifiable, Sendable {
        case bundle(InventoryItem)
        case data(CleanupCandidate)

        var item: InventoryItem {
            switch self {
            case let .bundle(item): item
            case let .data(candidate): candidate.item
            }
        }

        var id: URL { item.url }

        var category: String {
            switch self {
            case .bundle: "Application bundle"
            case let .data(candidate): candidate.category
            }
        }

        var isAppData: Bool {
            if case .data = self { return true }
            return false
        }
    }

    struct LiveState: Sendable {
        let runningIDs: [String]
        let runningPaths: [URL]
        let registered: [URL]
        let searchRoots: [URL]
        let recorded: [InstallationReceipt]
        var optionalMissing: Set<String>? = nil

        @MainActor static func current(for id: String) -> Self {
            let tracker = AppFootprintTracker.shared
            let running = NSWorkspace.shared.runningApplications
            return .init(runningIDs: running.compactMap(\.bundleIdentifier),
                         runningPaths: running.compactMap(\.bundleURL),
                         registered: tracker.registeredCopies(id: id),
                         searchRoots: tracker.history.roots,
                         recorded: tracker.history.known[id.lowercased(), default: []],
                         optionalMissing: tracker.history.optionalRootPaths)
        }
    }

    let app: InstalledApp
    let bundleID: String
    let entries: [Entry]
    let dataScan: AppDataScan

    static func canReview(_ app: InstalledApp) -> Bool {
        guard !app.systemApp,
              app.file.url.standardizedFileURL.path != Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path,
              let id = app.bundleID, CleanupCandidate.validBundleID(id) else { return false }
        return Bundle.main.bundleIdentifier?.caseInsensitiveCompare(id) != .orderedSame
    }

    init(app: InstalledApp, home: URL) throws {
        guard Self.canReview(app), let id = app.bundleID else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "This application is not available for uninstall review."])
        }
        try Self.verifyApp(app, bundleID: id)
        self.app = app
        bundleID = id
        // Validate associated data against the original app until the last move.
        let scope = AppDataScope(bundleID: id, selectedBundle: app.file.url)
        dataScan = scope.scan(home: home)
        entries = dataScan.candidates.map(Entry.data) + [.bundle(app.file)]
    }

    private static func verifyApp(_ app: InstalledApp, bundleID: String) throws {
        try app.file.verify(in: app.root, directory: true, unchanged: true)
        let plist = app.file.url.appendingPathComponent("Contents/Info.plist").standardizedFileURL
        guard plist.resolvingSymlinksInPath().path == plist.path,
              AppRootScan.bundleID(at: app.file.url)?.caseInsensitiveCompare(bundleID) == .orderedSame else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "The application bundle changed. Open the uninstall review again."
            ])
        }
    }

    func protectedDataLocations(_ state: LiveState) -> [URL] {
        protection(state).locations
    }

    func protection(_ state: LiveState) -> AppDataScope.Protection {
        AppDataScope(bundleID: bundleID, selectedBundle: app.file.url).protection(state)
    }

    func selection(_ selected: Set<URL>) -> [Entry] { entries.filter { selected.contains($0.id) } }

    private func verify(_ entry: Entry, state: LiveState) throws {
        try Self.verifyApp(app, bundleID: bundleID)
        try CleanupCandidate.requireAppsClosed([bundleID], running: state.runningIDs)
        if state.runningPaths.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == app.file.url.standardizedFileURL.path
        }) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Quit this application before moving it to Trash."
            ])
        }
        if case let .data(candidate) = entry {
            guard protectedDataLocations(state).isEmpty else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [
                    NSLocalizedDescriptionKey: "Another installation is present or its location could not be verified. Leave the associated data in place."
                ])
            }
            try candidate.verifyReady()
            try candidate.item.verifyReadable()
        }
    }

    struct Review: Identifiable, Sendable {
        let id = UUID()
        let entries: [Entry]
        let logicalBytes: Decimal
        fileprivate let plan: ApplicationUninstall
        fileprivate let directories: [URL: ReviewedDirectory]

        func size(of entry: Entry) -> Decimal {
            directories[entry.id]?.logicalBytes ?? Decimal(entry.item.bytes)
        }

        @MainActor
        func move(liveState: () -> LiveState, journal: TrashRecoveryJournal = .local,
                  trash: (@Sendable (URL) throws -> Void)? = nil) async -> ReviewedTrash.Result {
            await ReviewedTrash.move(entries, context: liveState, reviewedItem: { $0.item },
                                     reviewedDirectory: { directories[$0.id] }, verify: { entry, state in
                try plan.verify(entry, state: state)
                try directories[entry.id]?.verifyReady()
            }, journal: journal, trash: trash)
        }
    }

    func review(_ selected: Set<URL>) throws -> Review {
        let entries = selection(selected)
        guard !entries.isEmpty, entries.count == selected.count else { throw Self.changed() }
        try Self.verifyApp(app, bundleID: bundleID)

        var directories: [URL: ReviewedDirectory] = [:]
        var counted = Set<InventoryItem.Identity>()
        var bytes = Decimal.zero
        for entry in entries {
            try Task.checkCancellation()
            let root: URL
            switch entry {
            case .bundle: root = app.root
            case .data(let candidate):
                try candidate.verifyReady()
                try candidate.item.verifyReadable()
                if !candidate.isDirectory {
                    if counted.insert(entry.item.identity).inserted { bytes += Decimal(entry.item.bytes) }
                    continue
                }
                root = candidate.root
            }
            // Snapshot only the selected folders. No document contents are read.
            guard let snapshot = try ReviewedDirectory.scan(entry.id, in: root),
                  snapshot.item.identity == entry.item.identity else { throw Self.changed() }
            directories[entry.id] = snapshot
            for file in snapshot.fileSizes where counted.insert(file.identity).inserted {
                bytes += Decimal(file.bytes)
            }
        }
        return Review(entries: entries, logicalBytes: bytes, plan: self, directories: directories)
    }

    private static func changed() -> CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
            "The item or its location changed. Refresh the list before moving it to Trash."])
    }
}

struct ApplicationUninstallView: View {
    @Environment(\.locale) private var locale

    let app: InstalledApp
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var plan: ApplicationUninstall?
    @ViewState private var selected: Set<URL> = []
    @ViewState private var protection = AppDataScope.Protection()
    private var protectedLocations: [URL] { protection.locations }
    @ViewState private var review: ApplicationUninstall.Review?
    @ViewState private var preparing: Task<Void, Never>?
    @ViewState private var result: ReviewedTrash.Result?
    @ViewState private var moving = false
    @ViewState private var problem: String?
    @ViewState private var reviewDenied: URL?
    @ViewState private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Uninstall").font(.title2.bold())
            Text(app.name).font(.headline)
            Text("Choose the application bundle and associated data separately. Application Support and preferences may contain your data.")
                .foregroundStyle(.secondary)
            if let plan, result == nil {
                if !protectedLocations.isEmpty {
                    Text("Associated data is protected because another installation is present or its location could not be verified.")
                        .foregroundStyle(.secondary)
                    if let denied = protection.deniedFolder {
                        StorageReadWarning(count: protection.unreadable, deniedFolder: denied)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(protectedLocations, id: \.self) { url in
                                Text(url.path).font(.caption).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 74)
                }
                AppDataReadWarning(scan: plan.dataScan, reviewDenied: reviewDenied)
                List {
                    Section("Application bundle") {
                        selectionRow(.bundle(plan.app.file))
                    }
                    Section("Associated app data") {
                        if plan.entries.count == 1 {
                            let empty: LocalizedStringKey = plan.dataScan.unreadable > 0
                                ? "No accessible matching paths" : "No matching associated data found."
                            Text(empty).foregroundStyle(.secondary)
                        } else {
                            ForEach(plan.entries.filter(\.isAppData)) { selectionRow($0) }
                        }
                    }
                }.disabled(moving || preparing != nil)
            } else if problem == nil && result == nil {
                ProgressView("Finding associated app data…")
            }
            if let problem, result == nil {
                Text(LocalizedStringKey(problem)).foregroundStyle(.secondary)
            }
            if let preparing {
                HStack {
                    ProgressView("Checking selected files…").controlSize(.small)
                    Button("Cancel") { preparing.cancel() }
                }
            } else if moving {
                ProgressView("Moving selected items to Trash…").controlSize(.small)
            } else if let result {
                Text("Moved \(result.moved) of \(result.requested) selected items to Trash.")
                if result.restored > 0 { Text.restoredFromTrash(result.restored) }
                if !result.receipts.isEmpty {
                    TrashRecoveryButton(receipts: result.receipts) { restored in
                        self.result?.recordRestoration(restored)
                        onChange()
                    }
                }
                if result.moved > result.restored {
                    Text("You can restore these items from Trash in Finder.").foregroundStyle(.secondary)
                }
                if !result.failures.isEmpty {
                    List(result.failures) { failure in
                        VStack(alignment: .leading) {
                            Text(failure.id.path).textSelection(.enabled)
                            Text(LocalizedStringKey(failure.message)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                if result == nil || result?.moved == 0 {
                    Button("Refresh") { revision += 1 }.disabled(moving || preparing != nil)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(moving)
                if let plan, result == nil {
                    Button("Review Selected…") {
                        prepareReview(plan)
                    }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty || moving || preparing != nil)
                }
            }
        }
        .padding(24).frame(minWidth: 660, minHeight: 410)
        .interactiveDismissDisabled(moving)
        .navewaySheet(item: $review) { review in
            if let plan { confirmation(review, plan: plan) }
        }
        .task(id: revision) { await load() }
        .onDisappear { preparing?.cancel() }
    }

    private func selectionRow(_ entry: ApplicationUninstall.Entry) -> some View {
        HStack {
            Toggle(isOn: Binding(
                get: { selected.contains(entry.id) },
                set: { enabled in
                    if enabled { selected.insert(entry.id) }
                    else { selected.remove(entry.id) }
                }
            )) { entryDetails(entry) }
            .toggleStyle(.checkbox)
            .disabled(entry.isAppData && !protectedLocations.isEmpty)
            Spacer()
            Button("Show in Finder") {
                do { try FinderNavigation.reveal(entry.item) }
                catch {
                    selected.remove(entry.id)
                    problem = error.localizedDescription
                }
            }.controlSize(.small)
        }
    }

    private func entryDetails(_ entry: ApplicationUninstall.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(entry.category))
            Text(entry.id.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func prepareReview(_ plan: ApplicationUninstall) {
        guard preparing == nil, !moving, !selected.isEmpty else { return }
        problem = nil
        reviewDenied = nil
        let choices = selected
        preparing = Task {
            defer { preparing = nil }
            let task = Task.detached(priority: .utility) { try plan.review(choices) }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, choices == selected else { return }
                review = result
            } catch {
                guard !Task.isCancelled else { return }
                reviewDenied = AppDataScan.deniedLocation(error)
                if reviewDenied == nil { problem = error.localizedDescription }
            }
        }
    }

    private func confirmation(_ review: ApplicationUninstall.Review, plan: ApplicationUninstall) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(review.entries.count) selected items to Trash?").font(.title2.bold())
            Text("You can restore these items from Trash in Finder.").foregroundStyle(.secondary)
            LabeledContent("Selected file size") {
                Text(verbatim: UnifiedCleanup.Measurement.formattedSize(review.logicalBytes, locale: locale, exact: true))
                    .monospacedDigit()
            }
            Text("File sizes count hard links once across the selection. Free space can differ.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(review.entries) { entry in
                HStack(alignment: .firstTextBaseline) {
                    entryDetails(entry)
                    Spacer()
                    Text(verbatim: UnifiedCleanup.Measurement.formattedSize(review.size(of: entry), locale: locale, exact: true))
                        .monospacedDigit().layoutPriority(1)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { self.review = nil }.keyboardShortcut(.cancelAction)
                Button("Move Selected to Trash", role: .destructive) {
                    self.review = nil
                    moving = true
                    Task {
                        let outcome = await review.move(liveState: { .current(for: plan.bundleID) })
                        result = outcome
                        moving = false
                        if outcome.moved > 0 { onChange() }
                    }
                }
            }
        }.padding(24).frame(minWidth: 620, minHeight: 350)
    }

    private func load() async {
        plan = nil
        result = nil
        problem = nil
        reviewDenied = nil
        selected = []
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        do {
            let selected = try await Task.detached(priority: .utility) { try ApplicationUninstall(app: app, home: home) }.value
            let state = ApplicationUninstall.LiveState.current(for: selected.bundleID)
            let protected = await Task.detached(priority: .utility) { selected.protection(state) }.value
            guard !Task.isCancelled else { return }
            plan = selected
            protection = protected
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

}
