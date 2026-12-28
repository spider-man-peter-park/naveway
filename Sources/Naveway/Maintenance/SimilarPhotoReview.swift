import SwiftUI

struct SimilarPhotoResults: View {
    // Keep the previous scan alive while its rows disappear during a rescan.
    @ViewState var selection: SimilarPhotoSelection
    @ViewState private var comparison: SimilarPhotoComparison?
    let review: (SimilarPhotoCleanup) -> Void
    let onTrashReceipt: (TrashRecovery.Receipt) -> Void
    let onChange: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The photo with the most pixels is kept by default. Smart Select checks only photos similar to the one you keep. Changing it clears that group’s selection.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Smart Select") { selection.smartSelect() }
                Button("Clear selection") { selection.clear() }.disabled(selection.selected.isEmpty)
                Spacer()
                let size = selection.selectedBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                Text("\(selection.selected.count) selected · \(size)").monospacedDigit()
                Button("Review Selected…") {
                    if let batch = selection.review() { review(batch) }
                }
                .disabled(selection.selected.isEmpty)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6, pinnedViews: [.sectionHeaders]) {
                    ForEach(selection.report.groups) { group in
                        Section {
                            ForEach(group.files) { item in
                                HStack(spacing: 10) {
                                    controls(item, in: group).frame(width: 110)
                                    SimilarPhotoRow(item: item, folders: selection.report.folders,
                                                    canTrash: selection.selected.isEmpty) {
                                        selection.report.directMatches(for: item, in: group)
                                    } compare: { matches in
                                        if let pair = SimilarPhotoComparison(item: item, group: matches) {
                                            comparison = pair
                                        }
                                    } onTrashReceipt: { receipt in
                                        onTrashReceipt(receipt)
                                    } onChange: {
                                        onChange()
                                    }
                                }
                                .frame(minHeight: 70)
                            }
                        } header: {
                            Text("\(group.files.count) similar photos")
                                .font(.headline).accessibilityAddTraits(.isHeader)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .background(.regularMaterial)
                        }
                    }
                }
                .padding(.trailing, 12)
            }
        }
        .navewaySheet(item: $comparison) { pair in
            SimilarPhotoComparisonView(pair: pair, folders: selection.report.folders, canTrash: selection.selected.isEmpty) { receipt in
                if let receipt { onTrashReceipt(receipt) }
                comparison = nil
                onChange()
            }
        }
    }

    @ViewBuilder private func controls(_ item: InventoryItem, in group: DuplicateGroup) -> some View {
        if selection.keeper(in: group) == item {
            Label("Keep", systemImage: "checkmark.circle").foregroundStyle(.green)
                .accessibilityLabel(Text("Keep \(item.url.path)"))
        } else {
            VStack(spacing: 6) {
                if selection.canSelect(item) {
                    Toggle("Select \(item.url.path)", isOn: Binding(
                        get: { selection.selected.contains(item.id) },
                        set: { selection.select(item, enabled: $0) }
                    ))
                    .toggleStyle(.checkbox).labelsHidden()
                } else {
                    Text("Not similar to the retained photo").font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Button("Keep This Photo") { selection.keep(item, in: group) }
                    .buttonStyle(.link).font(.callout).accessibilityLabel(Text("Keep \(item.url.path)"))
            }
        }
    }
}

struct SimilarPhotoConfirmation: View {
    let review: SimilarPhotoCleanup
    let completed: ([TrashRecovery.Receipt]) -> Void
    let onRestored: (Set<TrashRecovery.Receipt.ID>) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ViewState private var operation: Task<Void, Never>?
    @ViewState private var outcome: ReviewedTrash.Result?

    var body: some View {
        Group {
            if let outcome {
                CleanupMoveResults(result: outcome, onRestored: { ids in
                    self.outcome?.recordRestoration(ids)
                    onRestored(ids)
                })
            } else {
                confirmation
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 410, idealHeight: 540)
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Similar Photos").font(.title2.bold())
            Text("Check each pair before moving the selected photos to Trash. Naveway will verify both files again. You can restore moved photos from Trash.")
                .fixedSize(horizontal: false, vertical: true)
            List(review.entries) { pair in
                HStack(alignment: .top, spacing: 16) {
                    column(pair.keeping, keep: true)
                    Divider()
                    column(pair.moving, keep: false)
                }
                .padding(.vertical, 8)
            }
            Text("Selected file size is the sum of file lengths. Moving files to Trash does not immediately free disk space.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let operation {
                    ProgressView("Verifying and moving files…").controlSize(.small)
                    Spacer()
                    Button("Stop") { operation.cancel() }
                } else {
                    let size = review.bytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                    Text("\(review.entries.count) selected · \(size)").monospacedDigit()
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Move to Trash", role: .destructive, action: confirm)
                }
            }
        }
        .padding(20)
    }

    private func column(_ item: InventoryItem, keep: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if keep {
                Label("Keep", systemImage: "checkmark.circle").foregroundStyle(.green)
            } else {
                Label("Move to Trash", systemImage: "trash").foregroundStyle(.red)
            }
            PhotoPreviewLoader(item: item, folders: review.folders, maxPixels: 480) { preview in
                Image(decorative: preview.image, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: .infinity).frame(height: 110)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                let size = item.bytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                Text(verbatim: "\(preview.width) × \(preview.height)  ·  \(size)").monospacedDigit().font(.callout)
            }
            Text(verbatim: item.url.path).font(.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func confirm() {
        guard operation == nil, outcome == nil else { return }
        operation = Task {
            let result = await review.move()
            outcome = result
            operation = nil
            completed(result.receipts)
        }
    }
}
