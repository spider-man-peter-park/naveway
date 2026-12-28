import SwiftUI

extension Text {
    static func restoredFromTrash(_ count: Int) -> Text {
        count == 1 ? Text("Restored 1 item from Trash.") : Text("Restored \(count) items from Trash.")
    }
}

struct CleanupMoveResults: View {
    let result: ReviewedTrash.Result
    var onRestored: ((Set<TrashRecovery.Receipt.ID>) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cleanup Results").font(.title2.bold())
            Text("Moved \(result.moved) of \(result.requested) selected items to Trash.")
            if result.restored > 0 { Text.restoredFromTrash(result.restored) }
            List(result.items.indices, id: \.self) { index in
                let item = result.items[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.url.lastPathComponent).font(.headline)
                    Text(verbatim: item.url.path).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    status(item.status)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
            }
            HStack {
                if let onRestored, !result.receipts.isEmpty {
                    TrashRecoveryButton(receipts: result.receipts, onRestored: onRestored)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 540, minHeight: 370)
    }

    @ViewBuilder private func status(_ status: ReviewedTrash.Item.Status) -> some View {
        switch status {
        case let .moved(receipt):
            Label("Moved to Trash", systemImage: "trash")
            if receipt == nil {
                Text("Use Put Back in Finder to restore this item.").font(.caption)
            }
        case .restored:
            Label("Restored from Trash", systemImage: "arrow.uturn.backward")
        case let .failed(message):
            Label("Move failed", systemImage: "exclamationmark.triangle")
            Text(LocalizedStringKey(message)).foregroundStyle(.secondary).textSelection(.enabled)
        case .notAttempted:
            if result.cancelled {
                Label("Skipped because the operation was cancelled.", systemImage: "pause.circle")
            } else {
                Label("Skipped because another item failed its checks.", systemImage: "pause.circle")
            }
        }
    }
}
