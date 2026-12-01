import AppKit
import SwiftUI
import UniformTypeIdentifiers

private func sizeLabel(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ItemActions: View {
    let item: InventoryItem
    let root: URL
    let isApp: Bool
    var canTrash = true
    var duplicateOf: InventoryItem? = nil
    var isDirectory = false
    var beforeTrash: (() throws -> Void)? = nil
    let onChange: () -> Void
    @ViewState private var confirming = false
    @ViewState private var failure: String?
    @ViewState private var verification: UUID?

    var body: some View {
        Group {
            if verification != nil {
                Button("Cancel verification") { verification = nil }
            } else {
                Menu("Actions") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    if canTrash {
                        Button("Move to Trash…", role: .destructive) { confirming = true }
                    }
                }
            }
        }
            .fixedSize()
            .confirmationDialog("Move \(item.url.lastPathComponent) to Trash?", isPresented: $confirming) {
                Button("Move to Trash", role: .destructive) {
                    if duplicateOf != nil { verification = UUID() }
                    else { moveToTrash() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(item.url.path)\nYou can restore this item from Trash in Finder.")
            }
            .task(id: verification) {
                guard let duplicateOf, let request = verification else { return }
                let work = Task.detached(priority: .utility) {
                    try DuplicateReport.sameContents(item, duplicateOf, in: root)
                }
                defer { if verification == request { verification = nil } }
                do {
                    let equal = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    guard !Task.isCancelled, verification == request else { return }
                    guard equal else {
                        failure = "The files now differ. Rescan before cleaning up."
                        return
                    }
                    moveToTrash()
                } catch {
                    if !Task.isCancelled, verification == request { failure = error.localizedDescription }
                }
            }
            .alert("Couldn’t move the item", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
    }

    private func moveToTrash() {
        do {
            try beforeTrash?()
            if let duplicateOf {
                try DuplicateReport.verifyPair(item, duplicateOf, in: root)
            } else {
                try item.verify(in: root, directory: isApp || isDirectory)
            }
            if isApp, NSWorkspace.shared.runningApplications.contains(where: {
                $0.bundleURL?.resolvingSymlinksInPath().path == item.url.path
            }) {
                failure = "Quit this application before moving it to Trash."
                return
            }
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            onChange()
        } catch { failure = error.localizedDescription }
    }
}

struct StorageView: View {
    @ViewState private var photoLibrary = false
    @ViewState private var showingDiskMap = false
    @ViewState private var showingMediaMigration = false
    @ViewState private var similarPhotos = false
    @ViewState private var largeFileBand = LargeFileBand.all
    @ViewState private var lastAccessAge = LargeFileAge.any
    @ViewState private var largeFileMode = false
    @ViewState private var duplicateMode = false
    @ViewState private var duplicates: DuplicateReport?
    @ViewState private var root: URL?
    @ViewState private var scanID = 0
    @ViewState private var report: StorageReport?
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Choose Folder…", systemImage: "folder") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let url = panel.url {
                        root = url.resolvingSymlinksInPath().standardizedFileURL
                        scanID += 1
                    }
                }
                Button("Disk Map…", systemImage: "rectangle.3.group") { showingDiskMap = true }
                Button("Media Migration…", systemImage: "externaldrive") { showingMediaMigration = true }
                if root != nil {
                    Button("Rescan", systemImage: "arrow.clockwise") { scanID += 1 }
                    Button("Similar Photos…", systemImage: "photo.on.rectangle") { similarPhotos = true }
                }
            }
            Button("Photos Library…", systemImage: "photo.stack") { photoLibrary = true }
            if let root {
                Picker("Report", selection: $duplicateMode) {
                    Text("Largest Files").tag(false)
                    Text("Exact Duplicates").tag(true)
                }.pickerStyle(.segmented)
                .onChange(of: duplicateMode) { scanID += 1 }
                if !duplicateMode {
                    HStack {
                        Toggle("Files over 50 MB", isOn: $largeFileMode)
                            .onChange(of: largeFileMode) { scanID += 1 }
                        if largeFileMode {
                            Picker("Size", selection: $largeFileBand) {
                                ForEach(LargeFileBand.allCases) { Text($0.rawValue).tag($0) }
                            }
                            Picker("Last accessed", selection: $lastAccessAge) {
                                ForEach(LargeFileAge.allCases) { Text($0.rawValue).tag($0) }
                            }
                        }
                    }
                }
                Text(root.path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if let error { Text(error) }
                else if duplicateMode {
                    if let duplicates {
                        if duplicates.groups.isEmpty {
                            ContentUnavailableView("No duplicate files found", systemImage: "doc.on.doc")
                        } else {
                            List {
                                ForEach(duplicates.groups) { group in
                                    Section("\(group.files.count) matching paths · \(sizeLabel(group.files[0].bytes)) each") {
                                        ForEach(group.files) { item in
                                            HStack {
                                                Text(item.url.path).lineLimit(1).truncationMode(.middle)
                                                    .help(item.url.path)
                                                Spacer()
                                                let keeper = group.files[0]
                                                if item.id == keeper.id {
                                                    Text("Keep").foregroundStyle(.secondary)
                                                }
                                                ItemActions(item: item, root: root, isApp: false,
                                                            canTrash: item.id != keeper.id, duplicateOf: keeper) {
                                                    scanID += 1
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        if duplicates.skipped > 0 {
                            Text("\(duplicates.skipped) unreadable items skipped.").foregroundStyle(.secondary)
                        }
                    } else { ProgressView("Comparing file contents…") }
                }
                else if let report {
                    Text("\(sizeLabel(report.bytes)) across \(report.count.formatted()) files").font(.headline)
                    let visible = largeFileMode ? report.filtered(band: largeFileBand, age: lastAccessAge) : report.largest
                    Text(largeFileMode ? "\(visible.count) matching files larger than 50 MB. Hidden items and package contents are skipped."
                         : "Largest files by logical size · up to 100 results. Hidden items and package contents are skipped.")
                        .font(.callout).foregroundStyle(.secondary)
                    if report.unreadable > 0 { Text("\(report.unreadable) unreadable items skipped.") }
                    List(visible) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.url.lastPathComponent).lineLimit(1)
                                if largeFileMode {
                                    Text("Last accessed \(Date(timeIntervalSince1970: Double(item.lastAccessSeconds)).formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text(item.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(sizeLabel(item.bytes)).monospacedDigit()
                            ItemActions(item: item, root: root, isApp: false) { scanID += 1 }
                        }
                    }
                } else { ProgressView("Scanning folder…") }
            } else {
                ContentUnavailableView("Choose a folder to analyze", systemImage: "internaldrive",
                                       description: Text("See which files take up the most space."))
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $photoLibrary) { PhotoLibraryWorkspace() }
        .sheet(isPresented: $showingDiskMap) {
            VStack(alignment: .trailing) {
                DiskMapWorkspace()
                Button("Done") { showingDiskMap = false }.keyboardShortcut(.cancelAction)
            }.padding().frame(minWidth: 640, minHeight: 460)
        }
        .sheet(isPresented: $showingMediaMigration) {
            MediaMigrationWorkspace()
        }
        .sheet(isPresented: $similarPhotos) {
            if let root { SimilarPhotosView(root: root) }
        }
        .task(id: scanID) {
            guard let root else { return }
            report = nil
            duplicates = nil
            error = nil
            if duplicateMode {
                let work = Task.detached(priority: .utility) { try DuplicateReport.scan(root) }
                do {
                    let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    if !Task.isCancelled { duplicates = result }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                return
            }
            let minimum: Int64? = largeFileMode ? 50_000_000 : nil
            let work = Task.detached(priority: .utility) { try StorageReport.scan(root, largerThan: minimum) }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { report = result }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct AppsView: View {
    @ViewState private var specialReview = false
    @ViewState private var showingBrowserManager = false
    @ViewState private var showingClassifiedJunk = false
    @ViewState private var showingOrphanedData = false
    @ViewState private var showingAppLanguages = false
    @ViewState private var apps: [InstalledApp] = []
    @ViewState private var cleanup: CleanupPreview.Scope?
    @ViewState private var loaded = false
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
        openAppData(bundleID: Bundle(url: url)?.bundleIdentifier, name: url.deletingPathExtension().lastPathComponent, bundle: url)
    }

    private func openAppData(bundleID: String?, name: String, bundle: URL? = nil) {
        guard let bundleID, CleanupCandidate.validBundleID(bundleID),
              bundleID != Bundle.main.bundleIdentifier else {
            bundleError = true
            return
        }
        cleanup = .app(name: name, data: AppDataScope(bundleID: bundleID, selectedBundle: bundle))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Find an application", text: $query).textFieldStyle(.roundedBorder)
                Button("Refresh", systemImage: "arrow.clockwise") { refreshID += 1 }
                Menu("Review") {
                    Button("Xcode, Mail and Sketch…") { specialReview = true }
                    Button("Classified Junk…") { showingClassifiedJunk = true }
                    Button("Possible App Leftovers…") { showingOrphanedData = true }
                    Button("Choose App Bundle…", action: chooseBundle)
                    Button("App Data by Bundle Identifier…") {
                        enteredBundleID = ""
                        identifierPrompt = true
                    }
                    Button("Browser Caches") { cleanup = .browser }
                    Button("Download Records, Passwords & Autofill…") { showingBrowserManager = true }
                    Button("Browser Privacy Data") { cleanup = .browserPrivacy }
                    Button("Application Languages…") { showingAppLanguages = true }
                    Button("Startup Items…") { cleanup = .launchAgents }
                }.fixedSize()
            }
            if loaded {
                List(apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { app in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(app.name)
                            Text(app.file.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(app.version).foregroundStyle(.secondary)
                        if !app.systemApp, app.file.url.path != Bundle.main.bundlePath {
                            Button("App Data…") {
                                openAppData(bundleID: app.bundleID, name: app.name, bundle: app.file.url)
                            }
                        }
                        ItemActions(item: app.file, root: app.root, isApp: true,
                                    canTrash: !app.systemApp && app.file.url.path != Bundle.main.bundlePath) {
                            refreshID += 1
                        }
                    }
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
        .sheet(isPresented: $specialReview) { SpecialStorageReview() }
        .sheet(isPresented: $showingBrowserManager) { BrowserPrivacyManager() }
        .sheet(isPresented: $showingClassifiedJunk) { ClassifiedJunkView() }
        .sheet(isPresented: $showingAppLanguages) { AppLanguagesView() }
        .sheet(isPresented: $showingOrphanedData) { OrphanedAppDataView() }
        .sheet(item: $cleanup) { scope in
            if case .launchAgents = scope {
                LaunchAgentsManagement()
            } else {
                CleanupPreview(scope: scope)
            }
        }
        .task(id: refreshID) {
            let result = await Task.detached(priority: .utility) { InstalledApp.discover() }.value
            if !Task.isCancelled { apps = result; loaded = true }
        }
    }
}
