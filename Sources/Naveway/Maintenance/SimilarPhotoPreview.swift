import AppKit
import ImageIO
import SwiftUI

struct SimilarPhotoPreview: Sendable {
    enum Failure: String, LocalizedError {
        case changed = "The photo changed or moved. Rescan the folder before continuing."
        case accessDenied = "Naveway cannot read this file. Check its permissions in Finder and try again."
        case unreadable = "The photo could not be opened."
        case groupChanged = "No other photo in this group could be verified. Rescan the folder before moving this photo."
        var errorDescription: String? { rawValue }
    }

    let image: CGImage
    let width: Int
    let height: Int

    static func checkedURL(_ item: InventoryItem, in root: URL) throws -> URL {
        do { return try checkedURL(item, in: ComparisonFolders([root])) }
        catch let error as CocoaError where error.code == .fileReadNoPermission { throw error }
        catch let reason as FolderScanExclusions.Reason { throw reason }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.changed }
    }

    static func checkedURL(_ item: InventoryItem, in folders: ComparisonFolders) throws -> URL {
        do { return try folders.previewURL(item) }
        catch let error as CocoaError where error.code == .fileReadNoPermission { throw error }
        catch let reason as FolderScanExclusions.Reason { throw reason }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.changed }
    }

    static func load(_ item: InventoryItem, in root: URL, maxPixels: Int) throws -> Self {
        try load(item, in: ComparisonFolders([root]), maxPixels: maxPixels)
    }

    static func load(_ item: InventoryItem, in folders: ComparisonFolders, maxPixels: Int) throws -> Self {
        try Task.checkCancellation()
        _ = try checkedURL(item, in: folders)
        let file = try item.openForReading()
        defer { try? file.close() }
        // Decode from the verified descriptor even if the path changes during thumbnail creation.
        let url = URL(fileURLWithPath: "/dev/fd/\(file.fileDescriptor)")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
              ] as CFDictionary) else { throw Failure.unreadable }
        try Task.checkCancellation()
        _ = try checkedURL(item, in: folders)
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return Self(image: image, width: rotated ? height : width, height: rotated ? width : height)
    }
}

struct SimilarPhotoComparison: Identifiable {
    let item: InventoryItem
    let others: [InventoryItem]
    var id: URL { item.id }

    init?(item: InventoryItem, group: DuplicateGroup) {
        guard group.files.contains(item) else { return nil }
        self.item = item
        others = group.files.filter { $0.identity != item.identity }
        guard !others.isEmpty else { return nil }
    }
}

struct ReviewedPhotoMove: Identifiable, Sendable {
    var id: URL { moving.id }
    let moving: InventoryItem
    let keeping: InventoryItem

    init?(pair: SimilarPhotoComparison, moving: InventoryItem, keeping: InventoryItem) {
        guard moving.identity != keeping.identity,
              (moving == pair.item && pair.others.contains(keeping)) ||
              (keeping == pair.item && pair.others.contains(moving)) else { return nil }
        self.moving = moving
        self.keeping = keeping
    }

    func move(in root: URL, journal: TrashRecoveryJournal = .local,
              using operation: ((URL) throws -> URL?)? = nil) throws -> TrashRecovery.Receipt? {
        try move(in: ComparisonFolders([root]), journal: journal, using: operation)
    }

    func move(in folders: ComparisonFolders, journal: TrashRecoveryJournal = .local,
              using operation: ((URL) throws -> URL?)? = nil) throws -> TrashRecovery.Receipt? {
        // Only the photo shown as retained can satisfy this review.
        _ = try SimilarPhotoPreview.checkedURL(keeping, in: folders)
        let url = try SimilarPhotoPreview.checkedURL(moving, in: folders)
        return try TrashRecovery.move(url, journal: journal, reviewed: moving, using: operation)
    }
}

struct PhotoPreviewLoader<Content: View>: View {
    let item: InventoryItem
    let folders: ComparisonFolders
    var maxPixels: Int
    @ViewBuilder let content: (SimilarPhotoPreview) -> Content
    @ViewState private var result: Result<SimilarPhotoPreview, Error>?

    var body: some View {
        VStack(alignment: .leading) {
            switch result {
            case .success(let preview):
                content(preview)
            case .failure(let error):
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Label(LocalizedStringKey(error.localizedDescription), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary).font(.callout)
                }
            case nil:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .task(id: item.id) {
            result = nil
            let work = Task.detached(priority: .utility) { [item, folders, maxPixels] in
                try SimilarPhotoPreview.load(item, in: folders, maxPixels: maxPixels)
            }
            let value = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            result = value.mapError { error in
                if let reason = error as? FolderScanExclusions.Reason { return reason }
                if SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                    return SimilarPhotoPreview.Failure.accessDenied
                }
                return error as? SimilarPhotoPreview.Failure ?? .unreadable
            }
        }
        .onDisappear { result = nil }
    }
}

private struct PhotoFileInfo: View {
    let item: InventoryItem
    let preview: SimilarPhotoPreview
    var reviewing = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            let size = item.bytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
            Text(verbatim: "\(preview.width) × \(preview.height)  ·  \(size)").monospacedDigit().font(.callout)
            if reviewing {
                ScrollView {
                    Text(verbatim: item.url.path).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 52)
            } else {
                Text(verbatim: item.url.deletingLastPathComponent().path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .help(item.url.path)
    }
}

struct SimilarPhotoRow: View {
    let item: InventoryItem
    let folders: ComparisonFolders
    var canTrash = true
    let matches: () -> DuplicateGroup
    let compare: (DuplicateGroup) -> Void
    let onTrashReceipt: (TrashRecovery.Receipt) -> Void
    let onChange: () -> Void
    @ViewState private var failure: String?

    var body: some View {
        PhotoPreviewLoader(item: item, folders: folders, maxPixels: 192) { preview in
            HStack(spacing: 10) {
                Image(decorative: preview.image, scale: 1).resizable().scaledToFit()
                    .frame(width: 84, height: 64).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                PhotoFileInfo(item: item, preview: preview)
                Spacer(minLength: 4)
                Button("Compare") { compare(matches()) }
                Button("Open") {
                    do {
                        let url = try SimilarPhotoPreview.checkedURL(item, in: folders)
                        if !NSWorkspace.shared.open(url) { throw SimilarPhotoPreview.Failure.unreadable }
                    } catch { failure = error.localizedDescription }
                }
                if let folder = folders.containing(item) {
                    ItemActions(item: item, root: folder.url, isApp: false, canTrash: canTrash,
                                beforeTrash: { try SimilarPhotoReport.verifyMove(item, from: matches(), in: folders) },
                                onTrashReceipt: onTrashReceipt, onChange: onChange)
                }
            }
            .buttonStyle(.borderless)
            .padding(.vertical, 3)
        }
        .alert("The location could not be opened.", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") { failure = nil } } message: {
            if let failure { Text(LocalizedStringKey(failure)) }
        }
    }
}

struct SimilarPhotoComparisonView: View {
    let pair: SimilarPhotoComparison
    let folders: ComparisonFolders
    var canTrash = true
    let onMoved: (TrashRecovery.Receipt?) -> Void
    @ViewState private var selected: URL?
    @ViewState private var loaded: Set<InventoryItem.Identity> = []
    @ViewState private var review: ReviewedPhotoMove?
    @ViewState private var moving = false
    @ViewState private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let index = pair.others.firstIndex { $0.id == selected } ?? 0
        let other = pair.others[index]
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(review == nil ? LocalizedStringKey("Compare Photos") : "Review Photo Move").font(.title2.bold())
                Spacer()
                if review == nil {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            HStack(spacing: 16) {
                column(pair.item, retaining: other)
                Divider()
                column(other, retaining: pair.item).id(other.id)
            }
            if let review {
                HStack {
                    Text("The selected photo can be restored from Trash.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if moving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Cancel") { self.review = nil }.keyboardShortcut(.cancelAction)
                        Button("Move to Trash", role: .destructive) { confirm(review) }
                    }
                }
            } else if pair.others.count > 1 {
                HStack {
                    Picker("Compare with", selection: Binding(get: { other.id }, set: { selected = $0 })) {
                        ForEach(pair.others) { item in
                            Text(verbatim: item.url.path).tag(item.id)
                        }
                    }
                    .lineLimit(1).truncationMode(.middle)
                    Button("Previous photo", systemImage: "chevron.left") {
                        if index > 0 { selected = pair.others[index - 1].id }
                    }
                    .labelStyle(.iconOnly).help("Previous photo").disabled(index == 0)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Next photo", systemImage: "chevron.right") {
                        if index + 1 < pair.others.count { selected = pair.others[index + 1].id }
                    }
                    .labelStyle(.iconOnly).help("Next photo").disabled(index + 1 == pair.others.count)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                }
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 400, idealHeight: 520)
        .interactiveDismissDisabled(moving)
        .alert("Couldn’t move the item", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") { error = nil } } message: {
            if let error { Text(LocalizedStringKey(error)) }
        }
    }

    private func column(_ item: InventoryItem, retaining other: InventoryItem) -> some View {
        PhotoPreviewLoader(item: item, folders: folders, maxPixels: 1600) { preview in
            VStack(alignment: .leading, spacing: 12) {
                if let review {
                    if review.moving.identity == item.identity {
                        Label("Move to Trash", systemImage: "trash").foregroundStyle(.red)
                    } else {
                        Label("Keep", systemImage: "checkmark.circle").foregroundStyle(.green)
                    }
                }
                Image(decorative: preview.image, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                PhotoFileInfo(item: item, preview: preview, reviewing: review != nil)
                if review == nil && canTrash {
                    Button("Move to Trash…", systemImage: "trash") {
                        review = ReviewedPhotoMove(pair: pair, moving: item, keeping: other)
                    }
                    .disabled(!loaded.contains(other.identity))
                    .accessibilityLabel(Text("Review moving \(item.url.path) to Trash"))
                }
            }
            .onAppear { loaded.insert(item.identity) }
            .onDisappear { loaded.remove(item.identity) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func confirm(_ review: ReviewedPhotoMove) {
        guard !moving else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                let receipt = try await Task.detached(priority: .userInitiated) { [folders] in
                    try review.move(in: folders)
                }.value
                onMoved(receipt)
            } catch {
                self.review = nil
                self.error = error.localizedDescription
            }
        }
    }
}
