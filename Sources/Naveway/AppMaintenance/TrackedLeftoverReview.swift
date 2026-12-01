import AppKit
import SwiftUI

struct TrackedLeftoverControls: View {
    @ObservedObject var tracker: AppFootprintTracker
    @ViewState private var expanded = false
    @ViewState private var requesting = false
    @ViewState private var permissions: String?
    var body: some View {
        DisclosureGroup("Installation history and folders", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Record installed bundle identifiers before uninstalling apps. Previously recorded apps can be reviewed for cleanup after all copies are gone.")
                    .font(.callout)
                HStack {
                    Button("Record Installed Apps") { tracker.refresh() }.disabled(tracker.busy)
                    Button("Add Applications Folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { tracker.add(root: url) }
                    }
                    if tracker.busy { ProgressView().controlSize(.small) }
                }
                ForEach(tracker.history.customRoots, id: \.self) { root in
                    HStack {
                        Text(root).font(.caption).textSelection(.enabled)
                        Button("Stop Scanning Folder") { tracker.forget(root: root) }
                    }
                }
                Toggle("Watch app folders and notify when an app is removed", isOn: Binding(get: { tracker.watching }, set: { enabled in
                    if !enabled { tracker.setWatching(false); return }
                    requesting = true
                    Task {
                        defer { requesting = false }
                        do {
                            if try await NavewayNotifications.shared.authorize() { tracker.setWatching(true); permissions = nil }
                            else { permissions = "Allow Naveway notifications in System Settings to receive removal alerts." }
                        } catch { permissions = error.localizedDescription }
                    }
                })).disabled(requesting)
                if let permissions { Text(permissions).font(.caption) }
                if let date = tracker.history.lastRecorded {
                    Text("Last recorded \(date.formatted()).").font(.caption).foregroundStyle(.secondary)
                }
                if let notice = tracker.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            }.padding(.vertical, 6)
        }
    }
}

struct TrackedLeftoverReview: View {
    let group: OrphanedAppDataGroup
    let file: OrphanedAppDataItem
    let changed: () -> Void
    @ObservedObject private var tracker = AppFootprintTracker.shared
    @Environment(\.dismiss) private var dismiss
    @ViewState private var space: CleanupSpace?
    @ViewState private var asking = false
    @ViewState private var working = false
    @ViewState private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review \(file.category)").font(.title2.bold())
            LabeledContent("Bundle identifier", value: group.bundleID)
            Text(file.item.url.path).textSelection(.enabled)
            if let space {
                LabeledContent("Allocated storage", value: (space.partial ? "At least " : "") + ByteCountFormatter.string(fromByteCount: space.bytes, countStyle: .file))
            } else if message == nil { ProgressView("Measuring this item…") }
            Text("Previously recorded installations").font(.headline)
            ForEach(Array(Set(tracker.history.known[group.id]?.map(\.bundlePath) ?? [])).sorted(), id: \.self) {
                Text($0).font(.caption).textSelection(.enabled)
            }
            if file.category == "Application Support" || file.category == "Preferences" {
                Text("This location may hold personal documents, settings or account state. Review its contents in Finder.").foregroundStyle(.secondary)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.item.url]) }
                Spacer()
                Button("Move to Trash…", role: .destructive) { asking = true }.disabled(space == nil)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 540)
        .disabled(working).interactiveDismissDisabled(working)
        .task {
            let selected = file
            let read = Task.detached(priority: .utility) { try CleanupSpace.read(selected) }
            do { space = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() } }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
        .confirmationDialog("Move this \(file.category) item to Trash?", isPresented: $asking) {
            Button("Move to Trash", role: .destructive, action: move)
            Button("Cancel", role: .cancel) {}
        } message: { Text(file.item.url.path + "\nRestore it using Put Back in Finder’s Trash.") }
    }

    private func move() {
        working = true
        let history = tracker.history
        Task {
            defer { working = false }
            do {
                let scan = try await Task.detached(priority: .userInitiated) {
                    try AppRootScan.read(roots: history.roots, optionalMissing: history.optionalRootPaths)
                }.value
                guard tracker.history.roots == history.roots,
                      tracker.history.status(for: group.bundleID, scan: scan, registered: tracker.registeredCopies(id: group.bundleID),
                                             running: tracker.runningIDs) == .removed else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "A copy is installed, running, or its folder could not be verified. Refresh the list."])
                }
                try file.item.verify(in: file.root, directory: file.isDirectory, unchanged: true)
                try FileManager.default.trashItem(at: file.item.url, resultingItemURL: nil)
                dismiss()
                changed()
            } catch { message = error.localizedDescription }
        }
    }
}
