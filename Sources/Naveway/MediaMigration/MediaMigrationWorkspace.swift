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
            .appendingPathComponent("Data/Library/Application Support")
        return FileManager.default.fileExists(atPath: directory.path) ? directory : nil
    }
}

@MainActor
struct MediaMigrationWorkspace: View {
    @ViewState private var app = ChatMediaSource.wechat
    @ViewState private var discovered: [ChatMediaChoice] = []
    @ViewState private var discoveryTask: Task<Void, Never>?
    @ViewState private var scopedChoice: ChatMediaChoice?
    @ViewState private var source: URL?
    @ViewState private var destination: URL?
    @ViewState private var includeData = false
    @ViewState private var plan: MediaMigrationPlan?
    @ViewState private var selection: Set<String> = []
    @ViewState private var receipts: [String: MediaCopyReceipt] = [:]
    @ViewState private var removed: Set<String> = []
    @ViewState private var issues: [String: String] = [:]
    @ViewState private var trashReview: [MigrationMediaFile] = []
    @ViewState private var showingTrashReview = false
    @ViewState private var work: Task<Void, Never>?
    @ViewState private var status = ""
    @ViewState private var availableBytes: Int64?

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chat Media Migration").font(.title2.bold())
            Text("Choose one account’s media folder and a separate destination. Files keep their relative paths. Moving originals may make old attachments unavailable in the chat app.")
                .foregroundStyle(.secondary)
            controls.disabled(work != nil)
            if let plan {
                HStack {
                    Text("\(plan.files.count) media files · \(size(plan.bytes))")
                    if let availableBytes { Text("\(size(availableBytes)) available at destination").foregroundStyle(.secondary) }
                }
                if !plan.unreadable.isEmpty {
                    DisclosureGroup("\(plan.unreadable.count) paths could not be read") {
                        ScrollView { Text(plan.unreadable.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 80)
                    }
                }
                fileList(plan)
                actions(plan)
            } else { Spacer() }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
            if let work { Button("Cancel operation") { work.cancel() } }
        }
        .padding(20)
        .frame(minWidth: 550, minHeight: 420)
        .onDisappear { work?.cancel(); discoveryTask?.cancel(); discoveryTask = nil }
        .sheet(isPresented: $showingTrashReview) { trashConfirmation }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Source app", selection: $app) {
                ForEach(ChatMediaSource.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            .onChange(of: app) { _, _ in
                discoveryTask?.cancel(); discoveryTask = nil; discovered = []; scopedChoice = nil; source = nil; resetPreview()
            }
            if app != .custom {
                HStack {
                    Button("Discover Account Folders…") { discover() }.disabled(discoveryTask != nil)
                    if discoveryTask != nil { ProgressView().controlSize(.small) }
                    if !discovered.isEmpty {
                        Menu("Select Account and Category") {
                            ForEach(discovered) { choice in
                                Button(choice.account.pathComponents.suffix(2).joined(separator: "/") + " · " + choice.category.rawValue) {
                                    scopedChoice = choice; source = choice.account; resetPreview()
                                }
                            }
                        }
                    }
                    if let scopedChoice { Text(scopedChoice.category.rawValue).foregroundStyle(.secondary) }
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
        let app = app, home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        discoveryTask = Task {
            let job = Task.detached(priority: .utility) { try ChatMediaDiscovery.discover(app, home: home) }
            do {
                let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                discovered = result.choices
                if result.truncated || result.unreadable > 0 { status = "Discovery was partial. You can choose another account folder manually." }
                else if result.choices.isEmpty { status = "No supported account layout was found. Choose an account folder manually." }
                else { status = "Choose the account and category to preview." }
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
            if !Task.isCancelled { discoveryTask = nil }
        }
    }

    private func folderRow(_ label: String, url: URL?, isSource: Bool) -> some View {
        HStack {
            Button(label) {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = !isSource
                panel.allowsMultipleSelection = false
                panel.directoryURL = url ?? (isSource ? app.suggestedFolder : nil)
                panel.message = isSource ? "Choose a media or profile directory for this account." : "Choose where the verified copies will be stored."
                guard panel.runModal() == .OK, let chosen = panel.url else { return }
                if isSource { scopedChoice = nil; source = chosen } else { destination = chosen }
                resetPreview()
            }
            Text(url?.path ?? "No folder selected").font(.caption).lineLimit(2).textSelection(.enabled)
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
                    if removed.contains(file.id) { Text("Original in Trash") }
                    else if let issue = issues[file.id] { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
                    else if receipts[file.id] != nil { Label("SHA-256 verified", systemImage: "checkmark.circle") }
                }.font(.caption)
            }
        }
        .overlay { if plan.files.isEmpty { Text("No matching media files.").foregroundStyle(.secondary) } }
    }

    private func actions(_ plan: MediaMigrationPlan) -> some View {
        let selected = plan.files.filter { selection.contains($0.id) && !removed.contains($0.id) }
        let uncopied = selected.filter { receipts[$0.id] == nil }
        let verified = selected.filter { receipts[$0.id] != nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu("Select files") {
                    Button("All uncopied") { selection = Set(plan.files.filter { receipts[$0.id] == nil }.map(\.id)) }
                    Button("All verified originals") { selection = Set(receipts.keys).subtracting(removed) }
                    Button("Clear selection") { selection = [] }
                }.fixedSize()
                Text("\(selected.count) selected · \(size(selected.reduce(0) { $0 + $1.stamp.bytes }))")
            }
            HStack {
                Button("Copy and verify (\(uncopied.count))") { run(uncopied, in: plan, trash: false) }.disabled(uncopied.isEmpty)
                Button("Review originals for Trash…") {
                    trashReview = verified
                    showingTrashReview = true
                }.disabled(verified.isEmpty)
            }
        }.disabled(work != nil)
    }

    private var trashConfirmation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(trashReview.count) originals to Trash?").font(.headline)
            Text("Quit the chat app first. Naveway will recheck both files before moving each original. Verified copies stay at the destination.")
            if let plan {
                Text("From \(plan.source.path)\nCopies at \(plan.destination.path)").font(.callout).textSelection(.enabled)
            }
            List(trashReview) { Text($0.id).textSelection(.enabled) }
            HStack {
                Button("Cancel") { showingTrashReview = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Move listed originals to Trash", role: .destructive) {
                    showingTrashReview = false
                    if let plan { run(trashReview, in: plan, trash: true) }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 300)
    }

    private func resetPreview() {
        plan = nil; selection = []; receipts = [:]; removed = []; issues = [:]
        availableBytes = nil; status = ""
    }

    private func preview() {
        guard let source, let destination, work == nil else { return }
        let includeData = includeData
        status = "Reading media file names and sizes…"
        let choice = scopedChoice
        work = Task {
            defer { work = nil }
            do {
                let next = try await background {
                    try ChatMediaMigration.preview(source: source, destination: destination, includeChatData: includeData, choice: choice)
                }
                let current = Dictionary(uniqueKeysWithValues: next.files.map { ($0.id, $0.stamp) })
                let previous = Dictionary(uniqueKeysWithValues: (plan?.files ?? []).map { ($0.id, $0.stamp) })
                if plan?.sourceIdentity == next.sourceIdentity, plan?.destinationIdentity == next.destinationIdentity {
                    receipts = receipts.filter { current[$0.key] != nil && current[$0.key] == previous[$0.key] }
                } else { receipts = [:] }
                removed = []; selection = []; issues = [:]; plan = next
                let volume = try? destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
                availableBytes = volume?.volumeAvailableCapacityForImportantUsage ?? volume?.volumeAvailableCapacity.map { Int64($0) }
                status = ""
            } catch { status = error is CancellationError ? "Preview cancelled." : error.localizedDescription }
        }
    }

    private func run(_ files: [MigrationMediaFile], in plan: MediaMigrationPlan, trash: Bool) {
        guard work == nil, !files.isEmpty else { return }
        work = Task {
            defer { work = nil }
            var completed = 0, failed = 0
            for (index, file) in files.enumerated() {
                if Task.isCancelled { break }
                status = "\(trash ? "Rechecking" : "Copying") \(index + 1) of \(files.count) · \(file.id)"
                do {
                    if trash {
                        if let bundleID = app.bundleID, !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
                            throw MediaMigrationError("Quit \(app.rawValue) before moving its originals.")
                        }
                        guard let receipt = receipts[file.id] else { throw MediaMigrationError("Copy and verify this file first.") }
                        try await background { try ChatMediaMigration.trashVerifiedOriginal(file, receipt: receipt, in: plan) }
                        removed.insert(file.id)
                    } else {
                        receipts[file.id] = try await background { try ChatMediaMigration.copy(file, in: plan) }
                    }
                    selection.remove(file.id); issues[file.id] = nil; completed += 1
                } catch is CancellationError { break }
                catch { issues[file.id] = error.localizedDescription; failed += 1 }
            }
            status = "\(Task.isCancelled ? "Cancelled. " : "")\(completed) \(trash ? "originals moved to Trash" : "copies verified"). \(failed) failed."
        }
    }

    private func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: operation)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
