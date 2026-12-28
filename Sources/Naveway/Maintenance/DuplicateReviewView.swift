import QuickLook
import SwiftUI

struct DuplicateReviewView: View {
    private var report: DuplicateReport { selection.visible }
    let rescan: () -> Void
    @Environment(\.locale) private var locale
    @ViewState private var selection: DuplicateSelection
    @ViewState private var review: DuplicateCleanup?
    @ViewState private var needsRescan = false
    @ViewState private var preview: URL?
    @ViewState private var failure: String?

    init(report: DuplicateReport, rescan: @escaping () -> Void) {
        self.rescan = rescan
        _selection = ViewState(initialValue: DuplicateSelection(report))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("File Type", selection: $selection.filters.kind) {
                    ForEach(DuplicateFilters.kinds) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .fixedSize()
                TextField("Search duplicate groups by name or path", text: $selection.filters.query)
                    .textFieldStyle(.roundedBorder)
                Button("Clear Filters") { selection.filters = DuplicateFilters() }
                    .disabled(selection.filters == DuplicateFilters())
            }
            HStack {
                Button("Smart Select") { selection.selectCopies(in: report) }
                    .help("Select the other copies in each visible group.")
                    .disabled(report.groups.isEmpty)
                Button("Clear selection") { selection.clear() }.disabled(selection.selected.isEmpty)
                Spacer()
                if selection.selected.isEmpty {
                    Text("\(selection.selected.count) of \(selection.totalCopies) selected").foregroundStyle(.secondary)
                } else {
                    Text("\(selection.selected.count) selected · \(size(selection.selectedBytes))").monospacedDigit()
                }
                Button("Review Selected…") {
                    review = selection.review(in: report)
                }.disabled(selection.selected.isEmpty)
            }
            if report.groups.isEmpty {
                Text("No matching duplicate groups.").foregroundStyle(.secondary)
            } else {
                Text(selection.filters == DuplicateFilters()
                     ? LocalizedStringKey("Keep one file in each group. Smart Select marks the other copies for review.")
                     : "Filters show whole groups. Changing a filter clears checkmarks and keeps your chosen originals.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            List {
                ForEach(report.groups) { group in
                    let keeper = selection.keeper(in: group)
                    Section {
                        ForEach(group.files) { item in
                            row(item, in: group, protected: item.id == keeper.id)
                        }
                    } header: {
                        HStack {
                            Text("\(group.files.count) matching paths · \(size(group.bytesPerCopy, exact: true)) each")
                            Spacer()
                            let selected = selection.allCopiesSelected(in: group)
                            Button(selected ? LocalizedStringKey("Clear Group") : "Select Other Copies") {
                                selection.selectCopies(in: group, enabled: !selected)
                            }
                            .buttonStyle(.borderless).controlSize(.small).fixedSize()
                        }
                    }
                }
            }
        }
        .onChange(of: selection.filters) { preview = nil }
        .quickLookPreview($preview)
        .alert("The location could not be opened.", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") { failure = nil } } message: {
            if let failure { Text(LocalizedStringKey(failure)) }
        }
        .navewaySheet(item: $review, onDismiss: {
            if needsRescan { needsRescan = false; rescan() }
        }) { batch in
            DuplicateConfirmation(batch: batch) { needsRescan = true }
        }
    }

    private func size(_ bytes: Int64, exact: Bool = false) -> String {
        bytes.formatted(ByteCountFormatStyle(style: .file, includesActualByteCount: exact && bytes >= 1_000, locale: locale))
    }

    private func row(_ item: InventoryItem, in group: DuplicateGroup, protected: Bool) -> some View {
        HStack(spacing: 10) {
            Toggle("Select \(item.url.lastPathComponent)", isOn: Binding(
                get: { selection.selected[item.id] != nil },
                set: { selection.select(item, in: group, enabled: $0) }
            )).toggleStyle(.checkbox).labelsHidden().disabled(protected)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(verbatim: item.url.deletingLastPathComponent().path).lineLimit(1)
                    .truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
            }
            .help(item.url.path)
            Spacer(minLength: 4)
            if protected {
                Label("Keep", systemImage: "checkmark.shield").foregroundStyle(.tint)
            } else {
                Button("Keep This Copy") { selection.keep(item, in: group) }
            }
            Button("Preview", systemImage: "eye") {
                do { preview = try report.folders.previewURL(item) }
                catch { failure = error.localizedDescription }
            }.labelStyle(.iconOnly).help("Preview")
            Button("Show in Finder", systemImage: "folder") {
                do { try report.folders.verifyForReview(item); try FinderNavigation.reveal(item) }
                catch { failure = error.localizedDescription }
            }.labelStyle(.iconOnly).help("Show in Finder")
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if !protected {
                Button("Keep This Copy") { selection.keep(item, in: group) }
                Button("Move to Trash…", role: .destructive) {
                    var single = selection
                    single.clear()
                    single.select(item, in: group, enabled: true)
                    review = single.review(in: report)
                }
            }
            Button("Show in Finder") {
                do { try report.folders.verifyForReview(item); try FinderNavigation.reveal(item) }
                catch { failure = error.localizedDescription }
            }
        }
    }
}

struct DuplicateConfirmation: View {
    let batch: DuplicateCleanup
    let completed: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ViewState private var operation: Task<Void, Never>?
    @ViewState private var result: ReviewedTrash.Result?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let result {
                outcome(result)
            } else {
                Text("Move \(batch.entries.count) selected items to Trash?").font(.title2.bold())
                Text("Naveway compares every copy with its retained file before moving anything. You can restore moved files from Trash.")
                    .foregroundStyle(.secondary)
                List(batch.entries) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Move to Trash", systemImage: "trash").foregroundStyle(.red)
                                .frame(width: 126, alignment: .leading)
                            Text(verbatim: entry.item.url.path)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            Label("Keep", systemImage: "checkmark.shield").foregroundStyle(.tint)
                                .frame(width: 126, alignment: .leading)
                            Text(verbatim: entry.keeper.url.path)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.vertical, 4)
                }
                HStack {
                    if let operation {
                        ProgressView("Verifying and moving copies…").controlSize(.small)
                        Spacer()
                        Button("Stop") { operation.cancel() }
                    } else {
                        let size = batch.bytes.formatted(ByteCountFormatStyle(
                            style: .file, includesActualByteCount: batch.bytes >= 1_000, locale: locale))
                        Text("\(batch.entries.count) selected · \(size)")
                        Spacer()
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        Button("Move to Trash", role: .destructive, action: confirm)
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 580, idealWidth: 660, minHeight: 360, idealHeight: 420)
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    private func confirm() {
        guard operation == nil, result == nil else { return }
        operation = Task {
            result = await batch.move()
            operation = nil
            completed()
        }
    }

    @ViewBuilder private func outcome(_ value: ReviewedTrash.Result) -> some View {
        Text("Moved \(value.moved) of \(value.requested) selected items to Trash.").font(.headline)
        if value.cancelled { Text("Stopped. Unprocessed files were left in place.") }
        if !value.failures.isEmpty {
            Text("Items that could not be moved")
            List(value.failures) { failure in
                VStack(alignment: .leading) {
                    Text(verbatim: failure.id.path).textSelection(.enabled)
                    Text(LocalizedStringKey(failure.message)).foregroundStyle(.secondary)
                }
            }
        }
        if value.restored > 0 { Text.restoredFromTrash(value.restored) }
        Spacer()
        HStack {
            if !value.receipts.isEmpty {
                TrashRecoveryButton(receipts: value.receipts) { result?.recordRestoration($0) }
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }
}
