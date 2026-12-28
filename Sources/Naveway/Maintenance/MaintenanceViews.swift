import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ItemActions: View {
    let item: InventoryItem
    let root: URL
    let isApp: Bool
    var canTrash = true
    var isDirectory = false
    var reviewAppData: (() -> Void)? = nil
    var reviewForTrash: (() -> Void)? = nil
    var beforeTrash: (() throws -> Void)? = nil
    var performReviewedMove: (() async throws -> Void)? = nil
    var onTrashReceipt: ((TrashRecovery.Receipt) -> Void)? = nil
    var showsMenu = true
    let onChange: () -> Void
    @ViewState private var confirming = false
    @ViewState private var failure: String?
    @ViewState private var finderProblem: String?
    @ViewState private var moving = false

    var body: some View {
        Group {
            if moving {
                ProgressView().controlSize(.small)
            } else if showsMenu {
                Menu("Actions") { fileButtons }
            } else {
                HStack { fileButtons }
            }
        }
            .fixedSize()
            .confirmationDialog("Move \(item.url.lastPathComponent) to Trash?", isPresented: $confirming) {
                Button("Move to Trash", role: .destructive) {
                    if let performReviewedMove {
                        moving = true
                        Task {
                            defer { moving = false }
                            do {
                                try await performReviewedMove()
                                onChange()
                            } catch { failure = error.localizedDescription }
                        }
                    } else {
                        moveToTrash()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(item.url.path)\nYou can restore this item from Trash in Finder.")
            }
            .alert("Couldn’t move the item", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: { Text(LocalizedStringKey(failure ?? "")) }
            .alert("The location could not be opened.", isPresented: Binding(
                get: { finderProblem != nil }, set: { if !$0 { finderProblem = nil } }
            )) {
                Button("OK") { finderProblem = nil }
            } message: {
                if let finderProblem { Text(LocalizedStringKey(finderProblem)) }
            }
    }

    @ViewBuilder private var fileButtons: some View {
        if let reviewAppData {
            Button("App Data…", action: reviewAppData)
        }
        Button("Show in Finder") {
            do { try FinderNavigation.reveal(item) }
            catch { finderProblem = error.localizedDescription }
        }
        if canTrash {
            if let reviewForTrash {
                Button("Review Cleanup…", action: reviewForTrash)
            } else {
                Button("Move to Trash…", role: .destructive) { confirming = true }
            }
        }
    }

    private func moveToTrash() {
        do {
            try beforeTrash?()
            try item.verify(in: root, directory: isApp || isDirectory, unchanged: true)
            if isApp, NSWorkspace.shared.runningApplications.contains(where: {
                $0.bundleURL?.resolvingSymlinksInPath().path == item.url.path
            }) {
                failure = "Quit this application before moving it to Trash."
                return
            }
            if let receipt = try TrashRecovery.move(item.url, journal: .local, reviewed: item) {
                onTrashReceipt?(receipt)
            }
            onChange()
        } catch { failure = error.localizedDescription }
    }
}

struct LargeFileFilterControls: View {
    @Binding var filters: LargeFileFilters

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack { typePicker; sizePicker; agePicker }.fixedSize()
                VStack(alignment: .leading, spacing: 8) {
                    HStack { typePicker; sizePicker }
                    agePicker
                }
            }
            .controlSize(.small)
            HStack {
                TextField("Search large files by name or path", text: $filters.query)
                    .textFieldStyle(.roundedBorder)
                Button("Clear Filters") { filters = LargeFileFilters() }
                    .disabled(filters == LargeFileFilters())
            }
        }
    }

    private var typePicker: some View {
        Picker("File Type", selection: $filters.kind) {
            ForEach(LargeFileKind.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }
    }

    private var sizePicker: some View {
        Picker("Size", selection: $filters.band) {
            ForEach(LargeFileBand.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }
    }

    private var agePicker: some View {
        Picker("Last accessed", selection: $filters.age) {
            ForEach(LargeFileAge.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }
    }
}

struct StorageView: View {
    var chooseFolder: @MainActor () -> URL? = StorageView.pickFolder
    @ViewState private var photoLibrary = false
    @ViewState private var showingUnifiedCleanup = false
    @ViewState private var personalStorage: PersonalStorage?
    @ViewState private var diskMap: DiskMapScope?
    @ViewState private var showingMediaMigration = false
    @ViewState private var similarPhotos = false
    @ViewState private var trashReceipts: [TrashRecovery.Receipt] = []
    @ViewState private var filters = LargeFileFilters()
    @ViewState private var rootAccessDenied = false
    @ViewState private var largeFileMode = false
    @ViewState private var grouping: LargeFileGrouping = .none
    @ViewState private var comparingFolders = false
    @ViewState private var findingLargeFiles = false
    @ViewState private var duplicateMode = false
    @ViewState private var duplicates: DuplicateReport?
    @ViewState private var root: URL?
    @ViewState private var scanID = 0
    @ViewState private var stoppedScan: Int?
    @ViewState private var scanProgress: StorageReport.Progress?
    @ViewState private var report: StorageReport?
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Choose Folder…", systemImage: "folder") {
                    if let url = chooseFolder() {
                        filters = LargeFileFilters()
                        root = url.resolvingSymlinksInPath().standardizedFileURL
                        scanID += 1
                    }
                }
                Button("Large Files…", systemImage: "doc.text.magnifyingglass") { findingLargeFiles = true }
                Button("Disk Map…", systemImage: "rectangle.3.group") { diskMap = .chosenFolder }
                Button("Media Migration…", systemImage: "externaldrive") { showingMediaMigration = true }
            }
            HStack {
                Button("Unified Cleanup…", systemImage: "sparkles") { showingUnifiedCleanup = true }
                Menu("Personal Files", systemImage: "folder") {
                    Button("Downloads…") { personalStorage = .downloads }
                    Button("Local Device Backups…") { personalStorage = .deviceBackups }
                    Button("Review Trash…") { diskMap = .homeTrash(home: FileManager.default.homeDirectoryForCurrentUser) }
                }
                Button("Photos Library…", systemImage: "photo.stack") { photoLibrary = true }
            }
            HStack {
                Button("Compare Folders…", systemImage: "folder.badge.plus") { comparingFolders = true }
                TrashRecoveryButton { restored in
                    trashReceipts.removeAll { restored.contains($0.id) }
                    scanID += 1
                }
                if root != nil {
                    Button("Rescan", systemImage: "arrow.clockwise") { scanID += 1 }
                    Button("Similar Photos…", systemImage: "photo.on.rectangle") { similarPhotos = true }
                }
            }
            if let root {
                Picker("Report", selection: $duplicateMode) {
                    Text("Largest Files").tag(false)
                    Text("Exact Duplicates").tag(true)
                }.pickerStyle(.segmented)
                .onChange(of: duplicateMode) { scanID += 1 }
                if !duplicateMode {
                    ViewThatFits(in: .horizontal) {
                        HStack { largeFileToggle; Spacer(minLength: 12); FileGroupingPicker(grouping: $grouping) }
                        VStack(alignment: .leading, spacing: 6) { largeFileToggle; FileGroupingPicker(grouping: $grouping) }
                    }
                    .controlSize(.small)
                    if largeFileMode {
                        LargeFileFilterControls(filters: $filters)
                    }
                }
                Text(verbatim: root.path).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle).textSelection(.enabled).help(root.path)
                if rootAccessDenied {
                    StorageAccessNotice(folder: root, excluded: 1, showsPathCount: true)
                }
                else if let error { Text(LocalizedStringKey(error)) }
                else if duplicateMode {
                    if let duplicates {
                        if let denied = duplicates.firstDeniedPath {
                            StorageAccessNotice(folder: denied, excluded: 1, showsPathCount: true)
                        }
                        FolderScanNotice(exclusions: duplicates.exclusions)
                        if duplicates.groups.isEmpty && (duplicates.skipped > 0 || !duplicates.exclusions.isEmpty) {
                            Text("No matches in the files Naveway could read.")
                        } else if duplicates.groups.isEmpty {
                            ContentUnavailableView("No duplicate files found", systemImage: "doc.on.doc")
                        } else {
                            DuplicateReviewView(report: duplicates) { scanID += 1 }
                                .id(scanID)
                        }
                        if duplicates.skipped > 0 {
                            Text("\(duplicates.skipped) unreadable items skipped.").foregroundStyle(.secondary)
                        }
                    } else { ProgressView("Comparing file contents…") }
                }
                else if let report, report.folders.items.first?.url == root {
                    if let denied = report.firstDeniedPath,
                       InventoryItem.physicalSystemPath(denied).path == InventoryItem.physicalSystemPath(root).path {
                        StorageAccessNotice(folder: root, excluded: report.unreadable, showsPathCount: true)
                    } else {
                        StorageFileResults(report: report, filters: largeFileMode ? filters : nil,
                                           grouping: grouping) { scanID += 1 }
                            .id(scanID)
                    }
                } else {
                    VStack(spacing: 12) {
                        StorageScanProgress(progress: scanProgress, largeFiles: largeFileMode)
                        Button("Cancel Scan") {
                            stoppedScan = scanID
                            error = "Scan cancelled."
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView("Choose a folder to analyze", systemImage: "internaldrive",
                                       description: Text("See which files take up the most space."))
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navewaySheet(isPresented: $showingUnifiedCleanup) { UnifiedCleanupView() }
        .navewaySheet(item: $personalStorage) { UnifiedCleanupView(scope: .personal($0)) }
        .navewaySheet(isPresented: $photoLibrary) { PhotoLibraryWorkspace() }
        .navewaySheet(item: $diskMap) { scope in
            VStack(alignment: .trailing) {
                DiskMapWorkspace(scope: scope)
                Button("Done") { diskMap = nil }.keyboardShortcut(.cancelAction)
            }.padding().frame(minWidth: 640, minHeight: 460)
        }
        .navewaySheet(isPresented: $showingMediaMigration) {
            MediaMigrationWorkspace(trashReceipts: $trashReceipts) { scanID += 1 }
        }
        .navewaySheet(isPresented: $findingLargeFiles) {
            FolderComparisonView(largeFiles: true, onChange: { scanID += 1 })
        }
        .navewaySheet(isPresented: $comparingFolders) { FolderComparisonView(onChange: { scanID += 1 }) }
        .navewaySheet(isPresented: $similarPhotos) {
            if let root { SimilarPhotosView(source: .folder(root), trashReceipts: $trashReceipts) { scanID += 1 } }
        }
        .task(id: stoppedScan == scanID ? nil : scanID) {
            let id = scanID
            guard let root, stoppedScan != id else { return }
            scanProgress = nil
            rootAccessDenied = false
            report = nil
            duplicates = nil
            error = nil
            if duplicateMode {
                let work = Task.detached(priority: .utility) { try DuplicateReport.scan(root) }
                do {
                    let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    if !Task.isCancelled { duplicates = result }
                } catch {
                    guard !Task.isCancelled else { return }
                    rootAccessDenied = SharedStorageReading.failureState(error as NSError) == .permissionDenied
                    self.error = error.localizedDescription
                }
                return
            }
            let minimum: Int64? = largeFileMode ? StorageReport.largeFileThreshold : nil
            let work = Task.detached(priority: .utility) {
                try StorageReport.scan(root, largerThan: minimum) { update in
                    Task { @MainActor in
                        if scanID == id, stoppedScan != id, report == nil { scanProgress = update }
                    }
                }
            }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled, id == scanID, stoppedScan != id { report = result }
            } catch {
                guard !Task.isCancelled else { return }
                rootAccessDenied = SharedStorageReading.failureState(error as NSError) == .permissionDenied
                self.error = error.localizedDescription
            }
        }
    }

    private static func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    private var largeFileToggle: some View {
        Toggle("Files over 50 MB", isOn: $largeFileMode)
            .fixedSize()
            .onChange(of: largeFileMode) {
                filters = LargeFileFilters()
                scanID += 1
            }
    }
}

struct AppsView: View {
    @ObservedObject var tracker = AppFootprintTracker.shared
    let reviewLeftovers: () -> Void
    @ViewState private var showingUnifiedCleanup = false
    @ViewState private var specialReview = false
    @ViewState private var showingSimulatorInventory = false
    @ViewState private var showingBrowserManager = false
    @ViewState private var showingMacDownloadLog = false
    @ViewState private var showingClassifiedJunk = false
    @ViewState private var showingSharedSystemStorage = false
    @ViewState private var showingAppLanguages = false
    @ViewState private var inventory: InstalledApp.Inventory?
    @ViewState private var uninstalling: InstalledApp?
    @ViewState private var cleanup: CleanupPreview.Scope?
    @ViewState private var browserReview: BrowserProfileCleanup?
    @ViewState private var refreshID = 0
    @ViewState private var query = ""
    @ViewState private var bundleError = false
    @ViewState private var identifierPrompt = false
    @ViewState private var enteredBundleID = ""

    private func chooseBundle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openAppData(bundleID: AppRootScan.bundleID(at: url), name: url.deletingPathExtension().lastPathComponent, bundle: url)
    }

    private func openAppData(bundleID: String?, name: String, bundle: URL? = nil) {
        guard let bundleID, CleanupCandidate.validBundleID(bundleID),
              Bundle.main.bundleIdentifier?.caseInsensitiveCompare(bundleID) != .orderedSame else {
            bundleError = true
            return
        }
        cleanup = .app(name: name, data: AppDataScope(bundleID: bundleID, selectedBundle: bundle))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Find by app name, bundle identifier or path", text: $query).textFieldStyle(.roundedBorder)
                Button("Refresh", systemImage: "arrow.clockwise") { refreshID += 1 }
            }
            HStack {
                Button("Unified Cleanup…", systemImage: "sparkles") { showingUnifiedCleanup = true }
                TrashRecoveryButton { _ in refreshID += 1 }
                Menu("Review") {
                    Button("Application Storage…") { specialReview = true }
                    Button("Simulator Inventory…") { showingSimulatorInventory = true }
                    Button("Classified Junk…") { showingClassifiedJunk = true }
                    Button("System Caches and Logs…") { showingSharedSystemStorage = true }
                    Button("Possible App Leftovers…", action: reviewLeftovers)
                    Button("Choose App Bundle…", action: chooseBundle)
                    Button("App Data by Bundle Identifier…") {
                        enteredBundleID = ""
                        identifierPrompt = true
                    }
                    Button("Browser Caches") { browserReview = .caches }
                    Button("Download Records, Passwords & Autofill…") { showingBrowserManager = true }
                    Button("macOS Download Log…") { showingMacDownloadLog = true }
                    Button("Browser Privacy Data") { browserReview = .privacy }
                    Button("Application Languages…") { showingAppLanguages = true }
                    Button("Startup Items…") { cleanup = .launchAgents }
                }.fixedSize()
            }
            if let inventory {
                if inventory.incomplete > 0 {
                    Text("Some applications or installation folders could not be verified.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let denied = inventory.deniedFolder {
                        StorageReadWarning(count: inventory.incomplete, deniedFolder: denied)
                    }
                }
                let matches = inventory.matching(query)
                if matches.isEmpty {
                    let empty: LocalizedStringKey = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "No applications found" : "No matching applications"
                    ContentUnavailableView(empty, systemImage: "app.dashed")
                } else {
                    List(matches) { app in appRow(app) }
                }
            } else { ProgressView("Reading applications…") }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .alert("App Data by Bundle Identifier", isPresented: $identifierPrompt) {
            TextField("com.example.app", text: $enteredBundleID)
            Button("Preview") {
                let identifier = enteredBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                openAppData(bundleID: identifier, name: identifier)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter the bundle identifier of an installed or previously removed application.")
        }
        .alert("Choose another application", isPresented: $bundleError) {
            Button("OK") {}
        } message: {
            Text("Use a bundle with a valid identifier other than Naveway’s.")
        }
        .navewaySheet(isPresented: $showingUnifiedCleanup) { UnifiedCleanupView() }
        .navewaySheet(isPresented: $specialReview) { SpecialStorageReview() }
        .navewaySheet(isPresented: $showingSimulatorInventory) { SimulatorInventoryView() }
        .navewaySheet(isPresented: $showingBrowserManager) { BrowserPrivacyManager() }
        .navewaySheet(isPresented: $showingMacDownloadLog) { MacDownloadLogView() }
        .navewaySheet(isPresented: $showingClassifiedJunk) { ClassifiedJunkView() }
        .navewaySheet(isPresented: $showingSharedSystemStorage) { SharedSystemStorageView() }
        .navewaySheet(isPresented: $showingAppLanguages) { AppLanguagesView() }
        .navewaySheet(item: $browserReview) { UnifiedCleanupView(scope: .browser($0)) }
        .navewaySheet(item: $uninstalling) { app in
            ApplicationUninstallView(app: app) { refreshID += 1 }
        }
        .navewaySheet(item: $cleanup) { scope in
            if case .launchAgents = scope {
                LaunchAgentsManagement()
            } else {
                CleanupPreview(scope: scope)
            }
        }
        .onChange(of: tracker.history.customRoots) { refreshID += 1 }
        .task(id: refreshID) {
            inventory = nil
            let roots = tracker.roots, optional = tracker.optionalRootPaths
            let worker = Task.detached(priority: .utility) {
                try InstalledApp.scan(in: roots, optionalMissing: optional)
            }
            do {
                let scan = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { inventory = scan }
            } catch {
                if !Task.isCancelled {
                    inventory = .init(apps: [], incomplete: roots.count, deniedFolder: AppDataScan.deniedLocation(error))
                }
            }
        }
    }

    private func appRow(_ app: InstalledApp) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                if let id = app.bundleID {
                    Text(verbatim: id).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        .font(.caption).foregroundStyle(.secondary).help(id)
                } else {
                    Text("Unable to verify this application.").font(.caption).foregroundStyle(.secondary)
                }
                Text(verbatim: app.file.url.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(app.file.url.path)
            }
            Spacer()
            Text(verbatim: app.version).lineLimit(1).foregroundStyle(.secondary).help(app.version)
            let canReview = ApplicationUninstall.canReview(app)
            if canReview {
                Button("Review Uninstall…") { uninstalling = app }
            }
            ItemActions(item: app.file, root: app.root, isApp: true, canTrash: false,
                        reviewAppData: canReview ? {
                            openAppData(bundleID: app.bundleID, name: app.name, bundle: app.file.url)
                        } : nil) {
                refreshID += 1
            }
        }
        .accessibilityElement(children: .contain)
    }
}
