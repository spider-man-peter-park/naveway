import QuickLook
import SwiftUI

extension StorageReport {
    func files(matching filters: LargeFileFilters?) -> [InventoryItem] {
        guard let filters else { return largest }
        return filtered(band: filters.band, age: filters.age, kind: filters.kind, query: filters.query)
    }
}

struct LargeFileCleanup: Identifiable, Sendable {
    let id = UUID()
    let folders: ComparisonFolders
    let items: [InventoryItem]
    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    init?(report: StorageReport, filters: LargeFileFilters?, selection: Set<URL>,
          grouping: LargeFileGrouping = .none) {
        guard !selection.isEmpty else { return nil }
        let items = report.files(matching: filters).filter { selection.contains($0.id) }
        // Never confirm a subset of a selection that went stale during a filter change.
        guard items.count == selection.count, Set(items.map(\.id)) == selection else { return nil }
        folders = report.folders
        self.items = grouping.groups(items, scannedAt: report.scannedAt).flatMap(\.files)
    }

    func checkedURL(for item: InventoryItem) throws -> URL {
        guard items.contains(item) else { throw TrashRecovery.Failure.reviewedItemChanged }
        try Self.verify(item, in: folders)
        return item.url
    }

    static func verify(_ file: InventoryItem, in folders: ComparisonFolders) throws {
        try folders.verifyForReview(file)
    }

    @MainActor func move(journal: TrashRecoveryJournal = .local, trash: (@Sendable (URL) throws -> Void)? = nil) async -> ReviewedTrash.Result {
        await ReviewedTrash.move(items, context: { folders }, reviewedItem: { $0 }, verify: { file, folders in
            try Self.verify(file, in: folders)
        }, journal: journal, trash: trash)
    }
}

struct LargeFileConfirmation: View {
    let review: LargeFileCleanup
    let completed: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ViewState private var operation: Task<Void, Never>?
    @ViewState private var outcome: ReviewedTrash.Result?
    @ViewState private var preview: URL?
    @ViewState private var previewFailure: String?

    var body: some View {
        Group {
            if let outcome {
                CleanupMoveResults(result: outcome, onRestored: { self.outcome?.recordRestoration($0) })
            } else {
                confirmation
            }
        }
        .frame(minWidth: 580, idealWidth: 660, minHeight: 380, idealHeight: 460)
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Selected Files").font(.title2.bold())
            Group {
                if review.folders.items.count > 1 {
                    Text("Naveway will check the original folders and all selected files before moving anything. You can restore moved files from Trash.")
                } else {
                    Text("Naveway will check the folder and each selected file again before moving anything. You can restore moved files from Trash.")
                }
            }.fixedSize(horizontal: false, vertical: true)
            List(review.items) { file in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: file.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(size(file.bytes)).monospacedDigit().fixedSize()
                        Button("Preview") {
                            do { preview = try review.checkedURL(for: file) }
                            catch { previewFailure = error.localizedDescription }
                        }
                        .buttonStyle(.borderless)
                        .disabled(operation != nil)
                    }
                    Text(verbatim: file.url.path).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
            Text("Selected file size is the sum of file lengths. Moving files to Trash does not immediately free disk space.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let operation {
                    ProgressView("Verifying and moving files…").controlSize(.small)
                    Spacer()
                    Button("Stop") { operation.cancel() }
                } else {
                    Text("\(review.items.count) selected · \(size(review.bytes))")
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Move to Trash", role: .destructive, action: confirm).disabled(preview != nil)
                }
            }
        }
        .padding(20)
        .quickLookPreview($preview)
        .alert("The location could not be opened.", isPresented: Binding(
            get: { previewFailure != nil }, set: { if !$0 { previewFailure = nil } }
        )) { Button("OK") { previewFailure = nil } } message: {
            if let previewFailure { Text(LocalizedStringKey(previewFailure)) }
        }
    }

    private func size(_ bytes: Int64) -> String {
        bytes.formatted(ByteCountFormatStyle(style: .file, includesActualByteCount: bytes >= 1_000, locale: locale))
    }

    private func confirm() {
        guard operation == nil, outcome == nil, preview == nil else { return }
        operation = Task {
            outcome = await review.move()
            operation = nil
            completed()
        }
    }
}
