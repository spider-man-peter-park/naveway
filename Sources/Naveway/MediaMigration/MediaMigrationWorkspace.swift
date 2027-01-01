import AppKit
import SwiftUI

enum ChatMediaSource: String, CaseIterable, Identifiable, Sendable {
    case wechat = "WeChat", qq = "QQ", work = "WeCom", custom = "Custom folder"
    var id: Self { self }
    var bundleID: String? {
        switch self {
        case .wechat: "com.tencent.xinWeChat"
        case .qq: "com.tencent.qq"
        case .work: "com.tencent.WeWorkMac"
        case .custom: nil
        }
    }

    var suggestedFolder: URL? {
        guard let bundleID else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directory = home.appendingPathComponent("Library/Containers").appendingPathComponent(bundleID)
            .appendingPathComponent(self == .work ? "Data/Documents/Profiles" : "Data/Library/Application Support")
        return FileManager.default.fileExists(atPath: directory.path) ? directory : nil
    }
}

// The data fork is written once and read twice for verification. Sample on the UI clock
// so large transfers do not queue a main-thread update for every block.
struct MediaMigrationActivity: View {
    let progress: Progress
    let file: MigrationMediaFile
    let index: Int
    let count: Int
    let copying: Bool

    init(_ file: MigrationMediaFile, index: Int, count: Int, copying: Bool) {
        self.file = file
        self.index = index
        self.count = count
        self.copying = copying
        let passes: Int64 = copying ? 3 : 2
        let bytes = file.stamp.bytes
        progress = Progress(totalUnitCount: bytes > 0 && bytes <= Int64.max / passes ? bytes * passes : -1)
    }

    var writing: Bool { copying && progress.completedUnitCount < file.stamp.bytes }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.15)) { _ in
            HStack(spacing: 10) {
                Group {
                    if writing { Text("Copying \(index) of \(count) · \(file.id)") }
                    else { Text("Rechecking \(index) of \(count) · \(file.id)") }
                }
                .lineLimit(1).truncationMode(.middle).help(file.id)
                Spacer(minLength: 0)
                if progress.isIndeterminate || progress.isFinished {
                    ProgressView().controlSize(.small)
                } else {
                    let fraction = progress.fractionCompleted
                    ProgressView(value: fraction).frame(width: 100)
                    Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                        .monospacedDigit()
                }
            }
        }
    }
}

@MainActor
struct MediaMigrationWorkspace: View {
    private enum Operation { case copy, verify, trash }

    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @Binding var trashReceipts: [TrashRecovery.Receipt]
    var chooseFolder: @MainActor (ChatMediaSource, URL?, Bool) -> URL? = MediaMigrationWorkspace.pickFolder
    let onChange: () -> Void
    @ViewState private var app = ChatMediaSource.wechat
    @ViewState private var discovery: ChatMediaDiscovery?
    @ViewState private var showingAccounts = false
    @ViewState private var scopedChoice: ChatMediaChoice?
    @ViewState private var source: URL?
    @ViewState private var destination: URL?
    @ViewState private var includeData = false
    @ViewState private var folderAge = ChatMediaFolderAge.all
    @ViewState private var plan: MediaMigrationPlan?
    @ViewState private var selection: Set<String> = []
    @ViewState private var receipts: [String: MediaCopyReceipt] = [:]
    @ViewState private var removed: Set<String> = []
    @ViewState private var removedOriginals: [TrashRecovery.Receipt.ID: String] = [:]
    @ViewState private var issues: [String: String] = [:]
    @ViewState private var trashReview: MediaOriginalsReview?
    @ViewState private var work: Task<Void, Never>?
    @ViewState private var activity: MediaMigrationActivity?
    @ViewState private var status: LocalizedStringKey?
    @ViewState private var availableBytes: Int64?

    private func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chat Media Migration").font(.title2.bold())
                Spacer()
                if let work {
                    Button("Cancel operation") { work.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            Text("Choose one account’s media folder and a separate destination. Files keep their relative paths. Moving originals may make old attachments unavailable in the chat app.")
                .foregroundStyle(.secondary)
            controls.disabled(work != nil)
            if let preview = plan {
                let plan = preview.filtered(by: folderAge)
                if scopedChoice != nil {
                    Picker("Folder created", selection: $folderAge) {
                        ForEach(ChatMediaFolderAge.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(work != nil)
                    .onChange(of: folderAge) { _, _ in selection = []; status = nil }
                    .help("Use the creation date of each media folder. Switch to Any time to include folders with unknown dates.")
                }
                WrappingControls {
                    if plan.files.count == 1 { Text("1 media file · \(size(plan.bytes))") }
                    else { Text("\(plan.files.count) media files · \(size(plan.bytes))") }
                    if let availableBytes { Text("\(size(availableBytes)) available at destination").foregroundStyle(.secondary) }
                }
                if !plan.unreadable.isEmpty {
                    let unreadable: LocalizedStringKey = plan.unreadable.count == 1
                        ? "1 path could not be read" : "\(plan.unreadable.count) paths could not be read"
                    DisclosureGroup(unreadable) {
                        ScrollView { Text(plan.unreadable.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 80)
                    }
                }
                fileList(plan).frame(minHeight: 100)
                actions(plan)
            } else {
                if let discovery, discovery.choices.isEmpty, let folder = discovery.firstUnreadable {
                    StorageAccessNotice(folder: folder, excluded: discovery.unreadable, showsPathCount: true)
                }
                Spacer()
            }
            if !trashReceipts.isEmpty {
                TrashRecoveryButton(receipts: $trashReceipts) { restored in
                    for id in restored {
                        if let file = removedOriginals.removeValue(forKey: id) { removed.remove(file) }
                    }
                    status = restored.count == 1 ? "Restored 1 item from Trash." : "Restored \(restored.count) items from Trash."
                    onChange()
                }
                .disabled(work != nil)
            }
            if let activity { activity }
            else if let status { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(20)
        .frame(minWidth: 550, minHeight: 540)
        .interactiveDismissDisabled(work != nil)
        .onDisappear { work?.cancel() }
        .navewaySheet(isPresented: $showingAccounts) {
            if let discovery {
                ChatMediaAccountPicker(discovery: discovery) { choice in
                    chooseSource(choice.account, choice: choice)
                }
            }
        }
        .navewaySheet(item: $trashReview) { review in
            MediaOriginalsConfirmation(review: review, cancel: { trashReview = nil }) {
                guard trashReview?.id == review.id else { return }
                trashReview = nil
                guard work == nil, review.matches(plan?.filtered(by: folderAge), selection: selection,
                                                  receipts: receipts, removed: removed) else {
                    status = "Verify both files again before moving the original."
                    return
                }
                run(review.files, in: review.plan, action: .trash)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Source app", selection: $app) {
                ForEach(ChatMediaSource.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: app) { _, _ in
                discovery = nil
                chooseSource(nil)
            }
            if app != .custom {
                WrappingControls {
                    Button("Discover Account Folders…") { discover() }
                    if let discovery, !discovery.choices.isEmpty {
                        Button("Select Account and Category") { showingAccounts = true }
                    }
                    if let scopedChoice { Text(LocalizedStringKey(scopedChoice.category.rawValue)).foregroundStyle(.secondary) }
                }
                if scopedChoice?.shared == true {
                    Label("The shared QQ cache may include files from multiple accounts. Review each file.", systemImage: "person.2")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            folderRow("Choose source…", url: source, isSource: true)
            folderRow("Choose destination…", url: destination, isSource: false)
            Toggle("Include opaque chat attachments (.dat) in this source folder", isOn: $includeData)
                .onChange(of: includeData) { _, _ in resetPreview() }
            Button("Preview files", systemImage: "list.bullet") { preview() }
                .disabled(source == nil || destination == nil)
        }
    }

    private func discover() {
        guard work == nil else { return }
        let app = app, home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        discovery = nil
        if scopedChoice != nil { chooseSource(nil) }
        status = "Looking for chat media folders…"
        work = Task {
            defer { work = nil }
            do {
                let result = try await background { try ChatMediaDiscovery.discover(app, home: home) }
                try Task.checkCancellation()
                discovery = result
                if !result.choices.isEmpty {
                    showingAccounts = true
                    status = "Choose the account and category to preview."
                } else if result.truncated {
                    status = "Discovery was partial. You can choose another account folder manually."
                } else if result.unreadable == 0 {
                    status = "No supported account layout was found. Choose an account folder manually."
                } else {
                    status = nil
                }
            } catch { status = error is CancellationError ? "Cancelled." : LocalizedStringKey(error.localizedDescription) }
        }
    }

    private func chooseSource(_ folder: URL?, choice: ChatMediaChoice? = nil) {
        scopedChoice = choice
        source = folder
        includeData = false
        resetPreview()
    }

    private static func pickFolder(_ app: ChatMediaSource, current: URL?, isSource: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = !isSource
        panel.allowsMultipleSelection = false
        panel.directoryURL = current ?? (isSource ? app.suggestedFolder : nil)
        let message = isSource ? "Choose a media or profile directory for this account." : "Choose where the verified copies will be stored."
        panel.message = NavewayPreferences.shared.text(message)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func folderRow(_ label: LocalizedStringKey, url: URL?, isSource: Bool) -> some View {
        HStack {
            Button(label) {
                guard let chosen = chooseFolder(app, url, isSource) else { return }
                if isSource { discovery = nil; chooseSource(chosen) }
                else { destination = chosen; resetPreview() }
            }
            Group {
                if let url { Text(verbatim: url.path).truncationMode(.middle).help(url.path) }
                else { Text("No folder selected") }
            }.font(.caption).lineLimit(2).textSelection(.enabled)
        }
    }

    private func fileList(_ plan: MediaMigrationPlan) -> some View {
        List(plan.files) { file in
            HStack {
                Toggle(isOn: Binding(get: { selection.contains(file.id) }, set: {
                    if $0 { selection.insert(file.id) } else { selection.remove(file.id) }
                })) { Text(file.id).textSelection(.enabled) }
                .toggleStyle(.checkbox)
                .disabled(removed.contains(file.id) || work != nil)
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(size(file.stamp.bytes)).monospacedDigit()
                    if scopedChoice != nil {
                        if let created = file.folderCreated {
                            let date = created.formatted(.dateTime.year().month().day().locale(locale))
                            Text("Folder created \(date)").foregroundStyle(.secondary)
                        } else {
                            Text("Folder date unavailable").foregroundStyle(.secondary)
                        }
                    }
                    if removed.contains(file.id) {
                        Text("Original in Trash")
                        if !removedOriginals.values.contains(file.id) {
                            Text("You can restore these items from Trash in Finder.")
                        }
                    }
                    else if let issue = issues[file.id] { Text(LocalizedStringKey(issue)).foregroundStyle(.red).textSelection(.enabled) }
                    else if receipts[file.id] != nil { Label("SHA-256 verified", systemImage: "checkmark.circle") }
                }.font(.caption)
            }
        }
        .overlay { if plan.files.isEmpty { Text("No matching media files.").foregroundStyle(.secondary) } }
    }

    private func actions(_ plan: MediaMigrationPlan) -> some View {
        let selected = plan.selectedFiles(selection, excluding: removed)
        let unverified = selected.filter { receipts[$0.id] == nil }
        return VStack(alignment: .leading, spacing: 8) {
            WrappingControls {
                Menu("Select files") {
                    Button("All unverified files") {
                        selection = plan.selectableIDs(verified: false, receipts: receipts, removed: removed)
                    }
                    Button("All verified originals") {
                        selection = plan.selectableIDs(verified: true, receipts: receipts, removed: removed)
                    }
                    Button("Clear selection") { selection = [] }
                }.fixedSize()
                Text("\(selected.count) selected · \(size(selected.reduce(0) { $0 + $1.stamp.bytes }))")
            }
            WrappingControls {
                Button("Copy and verify (\(unverified.count))") { run(unverified, in: plan, action: .copy) }
                    .disabled(unverified.isEmpty)
                Button("Verify Existing Copies") { run(unverified, in: plan, action: .verify) }
                    .disabled(unverified.isEmpty)
                    .help("Compare files at matching relative paths without writing to either folder.")
                Button("Review originals for Trash…") {
                    trashReview = MediaOriginalsReview(plan: plan, selection: selection, receipts: receipts, removed: removed)
                }.disabled(selected.count == unverified.count)
            }
        }.disabled(work != nil)
    }

    private func resetPreview() {
        trashReview = nil
        plan = nil; folderAge = .all; selection = []; receipts = [:]; removed = []; issues = [:]
        removedOriginals = [:]
        availableBytes = nil; status = nil
    }

    private func preview() {
        guard let source, let destination, work == nil else { return }
        let includeData = includeData
        let previous = plan
        let previousReceipts = receipts
        status = receipts.isEmpty ? "Reading media file names and sizes…" : "Checking previous copies and refreshing the preview…"
        let choice = scopedChoice
        work = Task {
            defer { work = nil }
            do {
                let (next, retained) = try await background {
                    let next = try ChatMediaMigration.preview(source: source, destination: destination,
                                                              includeChatData: includeData, choice: choice)
                    return (next, try ChatMediaMigration.retainedReceipts(previousReceipts, from: previous, in: next))
                }
                try Task.checkCancellation()
                let noLongerVerified = next.files.filter { previousReceipts[$0.id] != nil && retained[$0.id] == nil }
                receipts = retained
                removed = []; selection = []; plan = next
                issues = Dictionary(uniqueKeysWithValues: noLongerVerified.map { ($0.id, "Previous copy could not be verified.") })
                removedOriginals = [:]
                let volume = try? destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
                availableBytes = volume?.volumeAvailableCapacityForImportantUsage ?? volume?.volumeAvailableCapacity.map { Int64($0) }
                status = noLongerVerified.isEmpty ? nil : "Some copies could not be verified again. Review the originals and destination before retrying."
            } catch is CancellationError {
                status = "Preview cancelled."
            } catch {
                resetPreview()
                status = LocalizedStringKey(error.localizedDescription)
            }
        }
    }

    private func run(_ files: [MigrationMediaFile], in plan: MediaMigrationPlan, action: Operation) {
        guard work == nil, !files.isEmpty else { return }
        work = Task {
            defer { activity = nil; work = nil }
            var completed = 0, failed = 0
            for (index, file) in files.enumerated() {
                if Task.isCancelled { break }
                let current = MediaMigrationActivity(file, index: index + 1, count: files.count, copying: action == .copy)
                activity = current
                let progress = current.progress
                do {
                    switch action {
                    case .trash:
                        let bundleID = app.bundleID
                        let format = NavewayPreferences.shared.text("Quit %@ before moving its originals.")
                        let quitMessage = String(format: format, app.rawValue)
                        let requireClosed: @Sendable () throws -> Void = {
                            if let bundleID, !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
                                throw MediaMigrationError(quitMessage)
                            }
                        }
                        try requireClosed()
                        guard let receipt = receipts[file.id] else { throw MediaMigrationError("Verify both files again before moving the original.") }
                        let recovery: TrashRecovery.Receipt?
                        do {
                            recovery = try await background {
                                try ChatMediaMigration.trashVerifiedOriginal(file, receipt: receipt, in: plan,
                                                                            journal: .local, progress: progress,
                                                                            checkBeforeMove: requireClosed)
                            }
                        } catch {
                            if !Task.isCancelled { receipts[file.id] = nil }
                            throw error
                        }
                        if let recovery {
                            trashReceipts.append(recovery)
                            removedOriginals[recovery.id] = file.id
                        }
                        removed.insert(file.id)
                    case .copy:
                        receipts[file.id] = try await background { try ChatMediaMigration.copy(file, in: plan, progress: progress) }
                    case .verify:
                        receipts[file.id] = try await background { try ChatMediaMigration.verifyExistingCopy(file, in: plan, progress: progress) }
                    }
                    selection.remove(file.id); issues[file.id] = nil; completed += 1
                } catch is CancellationError { break }
                catch { issues[file.id] = error.localizedDescription; failed += 1 }
            }
            let outcome: LocalizedStringKey
            if action == .trash {
                outcome = completed == 1 ? "1 original moved to Trash. \(failed) failed."
                    : "\(completed) originals moved to Trash. \(failed) failed."
            } else {
                outcome = completed == 1 ? "1 copy verified. \(failed) failed."
                    : "\(completed) copies verified. \(failed) failed."
            }
            status = Task.isCancelled ? "Cancelled. \(Text(outcome))" : outcome
            if action == .trash && completed > 0 { onChange() }
        }
    }

    private func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: operation)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

struct MediaOriginalsConfirmation: View {
    let review: MediaOriginalsReview
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if review.files.count == 1 { Text("Move this original to Trash?") }
                else { Text("Move \(review.files.count) originals to Trash?") }
            }.font(.headline)
            Text("Quit the chat app first. Naveway will recheck both files before moving each original. Verified copies stay at the destination.")
            Text("Verification compares the file contents and resource forks. Check any tags and other metadata you need to keep.")
                .font(.callout).foregroundStyle(.secondary)
            Text("From \(review.plan.source.path)\nCopies at \(review.plan.destination.path)")
                .font(.callout).textSelection(.enabled)
            List(review.files) { file in
                LabeledContent {
                    Text(file.stamp.bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale)))
                } label: { Text(file.id).textSelection(.enabled) }
            }.frame(minHeight: 96)
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Move listed originals to Trash", role: .destructive, action: confirm)
            }
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 300)
    }
}

private struct ChatMediaAccountPicker: View {
    let discovery: ChatMediaDiscovery
    let select: (ChatMediaChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var query = ""

    private var matches: [ChatMediaChoice] {
        discovery.choices(matching: query) { NavewayPreferences.text($0, in: .simplifiedChinese) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Select Account and Category").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let folder = discovery.firstUnreadable {
                StorageAccessNotice(folder: folder, excluded: discovery.unreadable, showsPathCount: true)
            }
            if discovery.truncated {
                Text("Discovery was partial. You can choose another account folder manually.").foregroundStyle(.secondary)
            }
            if discovery.choices.contains(where: \.shared) {
                Label("The shared QQ cache may include files from multiple accounts. Review each file.", systemImage: "person.2")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Search accounts or categories", text: $query)
            let rows = matches
            List(rows) { choice in
                Button {
                    select(choice)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            if choice.shared { Text("Shared QQ cache").bold() }
                            else { Text(verbatim: choice.account.lastPathComponent).bold() }
                            Text(verbatim: choice.account.pathComponents.suffix(2).joined(separator: "/"))
                                .font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(LocalizedStringKey(choice.category.rawValue)).fixedSize()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(choice.account.path)
            }
            .frame(minHeight: 164)
            .overlay { if rows.isEmpty { Text("No matching accounts or categories.").foregroundStyle(.secondary) } }
        }
        .padding(20)
        .frame(width: 484).frame(idealHeight: 444)
    }
}
