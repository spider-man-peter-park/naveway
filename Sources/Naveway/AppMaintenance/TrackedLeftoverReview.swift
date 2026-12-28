import AppKit
import SwiftUI

struct TrackedLeftoverControls: View {
    @Environment(\.locale) private var locale
    @ObservedObject var tracker: AppFootprintTracker
    @ViewState private var expanded = false
    @ViewState private var requesting = false
    @ViewState private var notificationAccessRequested = false
    @ViewState private var permissionError: String?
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
                Toggle("Watch app folders and notify when an app is removed", isOn: Binding(
                    get: { tracker.watching }, set: requestWatching
                )).disabled(requesting)
                if !requesting && (tracker.watching || notificationAccessRequested) {
                    NavewayPermissionNotice(permission: .notifications)
                }
                if tracker.watchUnavailable {
                    HStack {
                        Text("macOS could not start watching these application folders.")
                        Button("Retry Folder Monitoring") { tracker.restore() }
                    }
                }
                if let permissionError { Text(LocalizedStringKey(permissionError)).font(.caption) }
                if let date = tracker.history.lastRecorded {
                    Text("Last recorded \(date.formatted(.dateTime.year().month().day().hour().minute().locale(locale))).").font(.caption).foregroundStyle(.secondary)
                }
                if let notice = tracker.notice {
                    Group {
                        switch notice {
                        case .recorded(let count): Text("Recorded \(count) installed bundle identifiers.")
                        case .removed(let filter): Text("Removed apps ready for leftover review: \(filter.display)")
                        case .failure(let message): Text(LocalizedStringKey(message))
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 6)
        }
    }

    private func requestWatching(_ enabled: Bool) {
        permissionError = nil
        notificationAccessRequested = enabled
        guard enabled else { tracker.setWatching(false); return }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                if try await NavewayNotifications.shared.authorize() { tracker.setWatching(true) }
            } catch { permissionError = error.localizedDescription }
        }
    }
}

struct TrackedLeftoverReview: View {
    let group: OrphanedAppDataGroup
    let file: OrphanedAppDataItem
    let changed: () -> Void
    @ObservedObject private var tracker = AppFootprintTracker.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ViewState private var review: ReviewedLeftover?
    @ViewState private var asking = false
    @ViewState private var working = false
    @ViewState private var message: String?
    @ViewState private var reviewDenied: URL?
    @ViewState private var outcome: Outcome?

    private enum Outcome {
        case moved(TrashRecovery.Receipt?)
        case restored
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review \(Text(LocalizedStringKey(file.category)))").font(.title2.bold())
            LabeledContent("Bundle identifier", value: group.bundleID)
            Text(file.item.url.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let review {
                sizes(review)
            } else if message == nil {
                ProgressView("Measuring this item…")
            }
            Text("Previously recorded installations").font(.headline)
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(Array(Set(tracker.history.known[group.id]?.map(\.bundlePath) ?? [])).sorted(), id: \.self) {
                        Text($0).font(.caption).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 84)
            if let outcome {
                switch outcome {
                case .moved(let receipt):
                    Text("This item was moved to Trash.")
                    if let receipt {
                        TrashRecoveryButton(receipts: [receipt]) { ids in
                            guard ids.contains(receipt.id) else { return }
                            self.outcome = .restored
                            changed()
                        }
                    } else {
                        Text("You can restore these items from Trash in Finder.").foregroundStyle(.secondary)
                    }
                case .restored:
                    Text("This item was restored to its original location.")
                }
            } else if file.category == "Application Support" || file.category == "Preferences" {
                Text("This location may hold personal documents, settings or account state. Review its contents in Finder.")
                    .foregroundStyle(.secondary)
            }
            if let message {
                if let reviewDenied {
                    StorageReadWarning(count: 1, deniedFolder: reviewDenied)
                } else {
                    Text(LocalizedStringKey(message)).foregroundStyle(.secondary)
                }
                Text("Return to the list and refresh before reviewing this item again.").font(.caption)
            }
            if working { ProgressView("Moving selected items to Trash…").controlSize(.small) }
            HStack {
                if outcome == nil {
                    Button("Show in Finder") {
                        do { try FinderNavigation.reveal(file.item) }
                        catch { invalidate(error) }
                    }
                }
                Spacer()
                if outcome == nil {
                    Button("Move to Trash…", role: .destructive) { asking = true }.disabled(review == nil)
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 540)
        .disabled(working).interactiveDismissDisabled(working)
        .task {
            let selected = file
            let read = Task.detached(priority: .utility) { try ReviewedLeftover(selected) }
            do {
                let measured = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
                if !Task.isCancelled, message == nil { review = measured }
            } catch {
                if !Task.isCancelled { invalidate(error) }
            }
        }
        .navewaySheet(isPresented: $asking) {
            if let review { confirmation(review) }
        }
    }

    private func sizes(_ review: ReviewedLeftover) -> some View {
        VStack(spacing: 6) {
            LabeledContent("Logical file size") {
                Text(verbatim: UnifiedCleanup.Measurement.formattedSize(review.logicalBytes, locale: locale, exact: true))
            }
            LabeledContent("Allocated storage") {
                Text(verbatim: UnifiedCleanup.Measurement.formattedSize(review.allocatedBytes, locale: locale, exact: true))
            }
        }.monospacedDigit()
    }

    private func confirmation(_ review: ReviewedLeftover) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move this \(NavewayPreferences.shared.text(file.category)) item to Trash?").font(.title2.bold())
            Text(verbatim: review.file.id.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            sizes(review)
            Text("You can restore these items from Trash in Finder.").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { asking = false }.keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) {
                    asking = false
                    move(review)
                }
            }
        }.padding(24).frame(width: 540)
    }

    private func invalidate(_ error: Error) {
        review = nil
        reviewDenied = AppDataScan.deniedLocation(error)
        message = error.localizedDescription
    }

    private func move(_ review: ReviewedLeftover) {
        guard !working, outcome == nil else { return }
        working = true
        let history = tracker.history
        Task {
            defer { working = false }
            do {
                let scan = try await Task.detached(priority: .userInitiated) {
                    try AppRootScan.read(roots: history.roots, optionalMissing: history.optionalRootPaths)
                }.value
                guard tracker.history.roots == history.roots else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "The installation folders changed. Refresh the list."])
                }
                let registered = Set([group.bundleID] + group.alternateBundleIDs).flatMap { tracker.registeredCopies(id: $0) }
                let receipt = try await Task.detached(priority: .userInitiated) { [group, current = tracker.history, running = tracker.runningIDs] in
                    try group.moveRecordedItem(review, history: current, scan: scan, registered: registered, running: running) {
                        try TrashRecovery.move($0, journal: .local, reviewed: review.file.item, directory: review.directory)
                    }
                }.value
                outcome = .moved(receipt)
                changed()
            } catch { invalidate(error) }
        }
    }
}
