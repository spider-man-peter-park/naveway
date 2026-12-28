import AppKit
import SwiftUI

struct TrashRecoveryButton: View {
    let receipts: [TrashRecovery.Receipt]?
    let history: HistoryRecovery?
    let onRestored: (Set<TrashRecovery.Receipt.ID>) -> Void
    @ViewState private var reviewing = false
    @ViewState private var restored: Set<TrashRecovery.Receipt.ID> = []
    @ViewState private var activation = 0

    init(receipts: [TrashRecovery.Receipt]? = nil, onRestored: @escaping (Set<TrashRecovery.Receipt.ID>) -> Void) {
        self.receipts = receipts
        history = nil
        self.onRestored = onRestored
    }

    init(history: HistoryRecovery, onRestored: @escaping (Set<TrashRecovery.Receipt.ID>) -> Void) {
        receipts = nil
        self.history = history
        self.onRestored = onRestored
    }

    init(receipts: Binding<[TrashRecovery.Receipt]>, onRestored: @escaping (Set<TrashRecovery.Receipt.ID>) -> Void) {
        self.init(receipts: receipts.wrappedValue) { ids in
            receipts.wrappedValue.removeAll { ids.contains($0.id) }
            onRestored(ids)
        }
    }

    var body: some View {
        Button(history?.button ?? "Review Restore…", systemImage: "arrow.uturn.backward") { reviewing = true }
            .navewaySheet(isPresented: $reviewing, onDismiss: finish) {
                TrashRecoveryReview(scopedReceipts: receipts, restored: $restored, history: history)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if !reviewing, receipts != nil { activation += 1 }
            }
            .task(id: activation) {
                guard activation > 0, !reviewing, let receipts else { return }
                let returned = await Task.detached(priority: .utility) {
                    TrashRecoveryJournal.local.review(receipts).returned
                }.value
                if !Task.isCancelled, !reviewing, !returned.isEmpty { onRestored(returned) }
            }
    }

    private func finish() {
        if !restored.isEmpty { onRestored(restored) }
        restored.removeAll()
    }
}

struct TrashRecoveryReview: View {
    let scopedReceipts: [TrashRecovery.Receipt]?
    @Binding var restored: Set<TrashRecovery.Receipt.ID>
    var history: HistoryRecovery? = nil
    @ViewState private var previewing: TrashRecovery.Receipt.ID?
    @ViewState private var preview: HistoryRecovery.Preview?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var snapshot: TrashRecoveryJournal.Snapshot?
    @ViewState private var selected: Set<TrashRecovery.Receipt.ID> = []
    @ViewState private var query = ""
    @ViewState private var issues: [TrashRecovery.Receipt.ID: String] = [:]
    @ViewState private var restoring = false
    @ViewState private var revealing: TrashRecovery.Receipt.ID?
    @ViewState private var revision = 0
    @Environment(\.locale) private var locale

    var body: some View {
        let remaining = snapshot?.receipts.filter { !restored.contains($0.id) } ?? []
        let review = TrashRecovery.RestoreSelection(remaining, selected: selected, query: query)
        VStack(alignment: .leading, spacing: 12) {
            Text(history?.title ?? "Restore Items from Trash").font(.title2.bold())
            if let snapshot {
                if snapshot.unreadable {
                    Text("Some recovery records could not be read. You can also use Put Back in Finder’s Trash.")
                        .foregroundStyle(.secondary)
                }
                if snapshot.superseded {
                    Text("Some older records were skipped because their names in Trash were reused.")
                        .foregroundStyle(.secondary)
                } else if !snapshot.unreadable && remaining.isEmpty && restored.isEmpty {
                    Text(history?.empty ?? "No items are available to restore.").foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Reading recovery records…").controlSize(.small)
            }
            if !remaining.isEmpty {
                if query.isEmpty {
                    Text("Select items to return to their original folders.").foregroundStyle(.secondary)
                } else {
                    Text("Showing \(review.visible.count) of \(remaining.count). Changing the search clears the selection.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    TextField("Search by original path or name in Trash", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: query) { selected.removeAll() }
                    Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).help("Clear Search").disabled(query.isEmpty)
                    if review.batch.isEmpty {
                        Button("Select Visible Items") { selected = Set(review.visible.map(\.id)) }
                            .disabled(review.visible.isEmpty)
                    } else {
                        Button("Clear Selection") { selected.removeAll() }
                    }
                }
                .disabled(restoring || revealing != nil || previewing != nil)
                List(review.visible) { receipt in
                    reviewRow(receipt, conflict: review.conflicts.contains(receipt.id))
                }
                .overlay {
                    if review.visible.isEmpty { Text("No matching items").foregroundStyle(.secondary) }
                }
                .disabled(restoring || revealing != nil || previewing != nil)
                if !review.conflicts.isEmpty {
                    Label("Choose only one version for each original path.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            if !restored.isEmpty { Text.restoredFromTrash(restored.count) }
            if restoring { ProgressView("Restoring selected items…").controlSize(.small) }
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(restoring || revealing != nil || previewing != nil)
                if !remaining.isEmpty {
                    Text("\(review.batch.count) of \(review.visible.count) selected").foregroundStyle(.secondary)
                }
                Spacer()
                Button(LocalizedStringKey(remaining.isEmpty || !restored.isEmpty ? "Done" : "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(restoring)
                if !remaining.isEmpty {
                    Button("Restore Selected") { restore(review) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!review.canRestore || restoring || revealing != nil || previewing != nil)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 590, minHeight: 390, alignment: .topLeading)
        .interactiveDismissDisabled(restoring)
        .navewayLocale()
        .navewaySheet(item: $preview) { HistoryRecoveryPreview(preview: $0) }
        .task(id: previewing) {
            guard let history, let previewing, let receipt = remaining.first(where: { $0.id == previewing }) else { return }
            defer { self.previewing = nil }
            do {
                let value = try await Task.detached(priority: .userInitiated) { try history.preview(receipt) }.value
                if !Task.isCancelled { preview = value }
            } catch {
                if !Task.isCancelled { issues[receipt.id] = error.localizedDescription }
            }
        }
        .task(id: revealing) {
            guard let revealing, let receipt = remaining.first(where: { $0.id == revealing }) else { return }
            defer { self.revealing = nil }
            do {
                let url = try await Task.detached(priority: .utility) { try TrashRecovery.locationInTrash(receipt) }.value
                if !Task.isCancelled { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } catch {
                if !Task.isCancelled { issues[receipt.id] = error.localizedDescription }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !restoring { revision += 1 }
        }
        .task(id: revision) {
            let available = await Task.detached(priority: .utility) { [scopedReceipts, history] in
                if let history { return history.snapshot() }
                if let scopedReceipts { return TrashRecoveryJournal.local.review(scopedReceipts) }
                return TrashRecoveryJournal.local.snapshot()
            }.value
            guard !Task.isCancelled, !restoring else { return }
            restored.formUnion(available.returned)
            let pending = Set(available.receipts.map(\.id)).subtracting(restored)
            selected.formIntersection(pending)
            issues = issues.filter { pending.contains($0.key) }
            snapshot = available
        }
    }

    private func reviewRow(_ receipt: TrashRecovery.Receipt, conflict: Bool) -> some View {
        Toggle(isOn: Binding(get: { selected.contains(receipt.id) }, set: { enabled in
            if enabled { selected.insert(receipt.id) }
            else { selected.remove(receipt.id) }
        })) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: receipt.original.lastPathComponent)
                    if conflict {
                        Label("Same original path", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.caption)
                    }
                }
                HStack {
                    let date = receipt.movedAt.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale))
                    Text("Moved to Trash on \(date)")
                    if let bytes = receipt.fileBytes {
                        Text(verbatim: UnifiedCleanup.Measurement.formattedSize(Decimal(bytes), locale: locale, exact: true))
                    }
                }.font(.caption).foregroundStyle(.secondary)
                Text(verbatim: receipt.original.path)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if receipt.trashed.lastPathComponent != receipt.original.lastPathComponent {
                    Text("Name in Trash: \(receipt.trashed.lastPathComponent)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if receipt.sessionOnly {
                    Text("This recovery record could only be kept until Naveway quits.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let issue = issues[receipt.id] {
                    Text(LocalizedStringKey(issue)).foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(.trailing, history == nil ? 30 : 64)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 12) {
                if history != nil {
                    if previewing == receipt.id {
                        ProgressView().controlSize(.small).accessibilityLabel("Preview")
                    } else {
                        Button("Preview…", systemImage: "eye") { previewing = receipt.id }
                            .help("Preview")
                    }
                }
                Button("Show in Trash", systemImage: "folder") { revealing = receipt.id }
                    .help("Show in Trash")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .accessibilityElement(children: .contain)
    }

    private func restore(_ review: TrashRecovery.RestoreSelection) {
        guard review.canRestore, !restoring, revealing == nil, previewing == nil else { return }
        let batch = review.batch
        restoring = true
        Task {
            let result = await Task.detached(priority: .utility) {
                TrashRecovery.restore(batch, journal: .local)
            }.value
            for item in batch { issues.removeValue(forKey: item.id) }
            issues.merge(result.failures) { _, current in current }
            restored.formUnion(result.restored)
            selected.subtract(result.restored)
            restoring = false
        }
    }
}
