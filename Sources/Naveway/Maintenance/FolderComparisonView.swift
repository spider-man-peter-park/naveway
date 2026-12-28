import SwiftUI

struct FolderComparisonView: View {
    var largeFiles = false
    var choose: @MainActor () -> [URL] = Self.pickFolders
    var onChange: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @ViewState private var folders = ComparisonFolders()
    @ViewState private var showingPhotos = false
    @ViewState private var receipts: [TrashRecovery.Receipt] = []
    @ViewState private var targeted = false
    private struct Request {
        let id = UUID()
        var additions: [URL] = []
    }

    @ViewState private var request: Request?
    private var checkingFolders: Bool { request?.additions.isEmpty == false }
    @ViewState private var report: DuplicateReport?
    @ViewState private var showFolders = false
    @ViewState private var largeReport: StorageReport?
    @ViewState private var progress: StorageReport.Progress?
    @ViewState private var grouping: LargeFileGrouping = .none
    @ViewState private var filters = LargeFileFilters()
    @ViewState private var issue: String?
    @ViewState private var denied: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Group {
                    if largeFiles { Text("Large Files") } else { Text("Compare Folders") }
                }.font(.title2.bold())
                Spacer()
                Button("Add Folders…", systemImage: "folder.badge.plus") {
                    _ = add(choose())
                }.disabled(request != nil)
                if largeFiles {
                    Button("Add Home Folder", systemImage: "house") {
                        _ = add([FileManager.default.homeDirectoryForCurrentUser])
                    }.disabled(request != nil)
                } else {
                    Button("Similar Photos…", systemImage: "photo.on.rectangle") { showingPhotos = true }
                        .disabled(folders.items.isEmpty || request != nil)
                }
                if request != nil && !checkingFolders {
                    Button("Cancel Scan") {
                        request = nil
                        progress = nil
                        issue = "Scan cancelled."
                    }
                } else {
                    Button { scan() } label: {
                        if report != nil || largeReport != nil { Text("Rescan") }
                        else if largeFiles { Text("Find Large Files") }
                        else { Text("Find Exact Duplicates") }
                    }
                    .keyboardShortcut(.defaultAction).disabled(folders.items.isEmpty || checkingFolders)
                }
            }
            if largeReport == nil {
                Group {
                    if largeFiles {
                        Text("Find files over 50 MB in the listed folders. Hidden files, symbolic links and package contents are skipped.")
                    } else {
                        Text("Only the listed folders will be compared. Hidden files, symbolic links and package contents are skipped.")
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
            Group {
                if largeReport != nil {
                    DisclosureGroup(isExpanded: $showFolders) {
                        folderList
                    } label: {
                        if folders.items.count == 1 { Text("1 folder scanned") }
                        else { Text("\(folders.items.count) folders scanned") }
                    }
                } else {
                    folderList
                }
            }
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                add(urls)
            } isTargeted: { targeted = $0 && request == nil }
            if !checkingFolders, let issue {
                Text(LocalizedStringKey(issue)).foregroundStyle(.secondary)
            }
            if let path = denied ?? report?.firstDeniedPath {
                StorageAccessNotice(folder: path, excluded: 1, showsPathCount: true)
            }
            if let largeReport {
                HStack {
                    Text("Files over 50 MB").font(.headline)
                    Spacer()
                    FileGroupingPicker(grouping: $grouping).disabled(checkingFolders)
                }.controlSize(.small)
                LargeFileFilterControls(filters: $filters).disabled(checkingFolders)
                StorageFileResults(report: largeReport, filters: filters, grouping: grouping) {
                    onChange()
                    scan()
                }.disabled(checkingFolders)
            } else if let report {
                FolderScanNotice(exclusions: report.exclusions)
                if report.skipped > 0 {
                    Text("\(report.skipped) unreadable items skipped.").font(.callout).foregroundStyle(.secondary)
                }
                if report.groups.isEmpty {
                    if report.skipped == 0 && report.exclusions.isEmpty {
                        ContentUnavailableView("No duplicate files found", systemImage: "doc.on.doc")
                    } else {
                        Text("No matches in the files Naveway could read.")
                    }
                } else {
                    DuplicateReviewView(report: report) { onChange(); scan() }
                        .disabled(checkingFolders)
                }
            } else if request != nil && !checkingFolders {
                if largeFiles {
                    StorageScanProgress(progress: progress, largeFiles: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("Comparing file contents…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Spacer(minLength: 0)
            HStack {
                if checkingFolders {
                    // Keep cancellation away from the scan button when a check finishes during a click.
                    Button("Cancel Check") { request = nil }.keyboardShortcut(.cancelAction)
                    ProgressView().controlSize(.small)
                    Text("Checking folders…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(checkingFolders ? nil : .cancelAction)
            }
        }
        .padding(20).frame(minWidth: largeFiles ? 710 : 660, minHeight: largeFiles ? 600 : 530)
        .navewaySheet(isPresented: $showingPhotos) {
            SimilarPhotosView(source: .folders(folders), trashReceipts: $receipts) {
                resetReport()
                onChange()
            }
        }
        .task(id: request?.id) { [request] in
            guard let request, request.id == self.request?.id else { return }
            let id = request.id
            let snapshot = folders
            defer { if self.request?.id == id { self.request = nil; progress = nil } }
            do {
                if !request.additions.isEmpty {
                    let worker = Task.detached(priority: .userInitiated) {
                        var proposed = snapshot
                        try proposed.add(request.additions)
                        return proposed
                    }
                    let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    guard !Task.isCancelled && id == self.request?.id else { return }
                    if result.items.count != snapshot.items.count {
                        folders = result
                        resetReport()
                    } else {
                        issue = nil
                        denied = nil
                    }
                } else if largeFiles {
                    let worker = Task.detached(priority: .utility) {
                        try StorageReport.scan(in: snapshot) { update in
                            Task { @MainActor in
                                if self.request?.id == id { progress = update }
                            }
                        }
                    }
                    let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    guard !Task.isCancelled && id == self.request?.id else { return }
                    largeReport = result
                } else {
                    let worker = Task.detached(priority: .utility) { try DuplicateReport.scan(in: snapshot) }
                    let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    guard !Task.isCancelled && id == self.request?.id else { return }
                    report = result
                }
            } catch {
                guard !Task.isCancelled && id == self.request?.id else { return }
                show(error)
            }
        }
    }

    private var folderList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Drop folders here or choose them in Finder.", systemImage: "tray.and.arrow.down")
                .foregroundStyle(.secondary)
            if !folders.items.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(folders.items) { folder in
                            HStack {
                                Image(systemName: "folder").foregroundStyle(.tint)
                                Text(verbatim: folder.url.path).lineLimit(1).truncationMode(.middle)
                                    .help(folder.url.path).textSelection(.enabled)
                                Spacer()
                                Button("Remove from Scan", systemImage: "minus.circle") {
                                    folders.remove(folder)
                                    resetReport()
                                }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .help("Remove from Scan").disabled(request != nil)
                            }
                        }
                    }
                }
                .frame(height: min(100, CGFloat(folders.items.count) * 25))
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted ? Color.accentColor : .clear, lineWidth: 2))
    }

    private func add(_ urls: [URL]) -> Bool {
        guard request == nil, !urls.isEmpty else { return false }
        request = Request(additions: urls)
        return true
    }

    private func resetReport() {
        report = nil
        largeReport = nil
        showFolders = false
        progress = nil
        issue = nil
        denied = nil
    }

    private func show(_ error: Error) {
        let details = error as NSError
        if SharedStorageReading.failureState(details) == .permissionDenied,
           let path = details.userInfo[NSFilePathErrorKey] as? String {
            denied = URL(fileURLWithPath: path)
            issue = nil
        } else {
            denied = nil
            issue = error.localizedDescription
        }
    }

    private func scan() {
        guard !folders.items.isEmpty, request == nil else { return }
        resetReport()
        request = Request()
    }

    private static func pickFolders() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        return panel.runModal() == .OK ? panel.urls : []
    }
}
