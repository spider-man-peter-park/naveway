import AppKit
import Photos

struct LibraryScanProgress: Sendable {
    var examined = 0
    var total = 0
    var indexed = 0
    var skipped: Int { examined - indexed }
}

struct PhotoDeletionPlan: Sendable {
    let keeper: LibraryPhoto
    let selected: [LibraryPhoto]

    init(keeper: LibraryPhoto, members: [LibraryPhoto], selectedIDs: Set<String>) throws {
        let selected = members.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty, selected.count <= 30, Set(selected.map(\.id)) == selectedIDs, selected.count == selectedIDs.count,
              !selectedIDs.contains(keeper.id) else { throw PhotoReviewError.selection }
        self.keeper = keeper
        self.selected = selected
    }

    func verify(current: [String: LibraryPhoto], deletable: Set<String>) throws {
        guard keeper.modified != nil, current[keeper.id] == keeper,
              selected.allSatisfy({ $0.modified != nil && current[$0.id] == $0 && deletable.contains($0.id) })
        else { throw PhotoReviewError.changed }
    }
}

actor PhotoLibraryScan {
    private var index: PhotoLibraryIndex?

    func run(progress: @Sendable (LibraryScanProgress) async -> Void) async throws -> LibraryScanProgress {
        guard Self.hasAccess else { throw PhotoReviewError.permission }
        let store = try PhotoLibraryIndex()
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = .typeUserLibrary
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var state = LibraryScanProgress(total: assets.count)
        await progress(state)
        let batchSize = 32
        for start in stride(from: 0, to: assets.count, by: batchSize) {
            guard Self.hasAccess else { throw PhotoReviewError.permission }
            try store.transaction {
                for offset in start..<min(start + batchSize, assets.count) {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let asset = assets.object(at: offset)
                        state.examined += 1
                        // Keep Live Photos, burst sets and animated images out of still-photo cleanup.
                        guard !asset.mediaSubtypes.contains(.photoLive), asset.burstIdentifier == nil,
                              asset.playbackStyle == .image,
                              let thumb = Self.thumbnail(for: asset, longEdge: 128),
                              let signature = PhotoSignature.make(from: thumb) else { return }
                        try store.insert(Self.snapshot(asset), signature: signature)
                        state.indexed += 1
                    }
                }
            }
            await progress(state)
        }
        try Task.checkCancellation()
        index = store
        return state
    }

    func groups(after cursor: Int64) throws -> (items: [LibraryMatchGroup], hasNext: Bool) {
        guard Self.hasAccess, let index else { throw PhotoReviewError.permission }
        let page = try index.groups(after: cursor, limit: 13)
        return (Array(page.prefix(12)), page.count > 12)
    }
    func members(_ group: LibraryMatchGroup, after cursor: String) throws -> [LibraryPhoto] {
        guard Self.hasAccess, let index else { throw PhotoReviewError.permission }
        return try index.members(group, after: cursor)
    }

    static var hasAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }
    static func snapshot(_ asset: PHAsset) -> LibraryPhoto {
        .init(id: asset.localIdentifier, modified: asset.modificationDate, created: asset.creationDate,
              width: asset.pixelWidth, height: asset.pixelHeight)
    }
    private static func thumbnail(for asset: PHAsset, longEdge: Int) -> CGImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .exact
        var result: CGImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: longEdge, height: longEdge),
                                               contentMode: .aspectFit, options: options) { image, _ in
            result = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return result
    }

    static func preview<Asset, Output>(for expected: LibraryPhoto, allowed: () -> Bool,
                                       fetch: () -> Asset?, describe: (Asset) -> LibraryPhoto,
                                       read: (Asset) async throws -> Output) async throws -> Output {
        func reviewedAsset() throws -> Asset {
            try Task.checkCancellation()
            guard allowed() else { throw PhotoReviewError.permission }
            guard let asset = fetch(), describe(asset) == expected else { throw PhotoReviewError.changed }
            try Task.checkCancellation()
            return asset
        }
        let result = try await read(reviewedAsset())
        // Limited access can change while PhotoKit returns a local preview
        // without a change to the authorization status. Refetch by identifier.
        _ = try reviewedAsset()
        return result
    }

    private static func preview<Output>(for expected: LibraryPhoto,
                                        read: (PHAsset) async throws -> Output) async throws -> Output {
        try await preview(for: expected, allowed: { hasAccess }, fetch: {
            PHAsset.fetchAssets(withLocalIdentifiers: [expected.id], options: nil).firstObject
        }, describe: snapshot, read: read)
    }

    static func thumbnail(for expected: LibraryPhoto) async -> CGImage? {
        try? await preview(for: expected) { thumbnail(for: $0, longEdge: 96) }
    }

    static func original(_ expected: LibraryPhoto) async throws -> PHContentEditingInput {
        try await preview(for: expected, read: requestOriginal)
    }

    private static func requestOriginal(_ asset: PHAsset) async throws -> PHContentEditingInput {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = false
        return try await withCheckedThrowingContinuation { continuation in
            asset.requestContentEditingInput(with: options) { input, _ in
                guard let input, let url = input.fullSizeImageURL, url.isFileURL else {
                    continuation.resume(throwing: PhotoReviewError.unavailable); return
                }
                continuation.resume(returning: input)
            }
        }
    }

    static func remove(_ plan: PhotoDeletionPlan) async throws {
        try Task.checkCancellation()
        guard hasAccess else { throw PhotoReviewError.permission }
        let ids = [plan.keeper.id] + plan.selected.map(\.id)
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var current: [String: LibraryPhoto] = [:], deletable = Set<String>(), targets: [PHAsset] = []
        assets.enumerateObjects { asset, _, _ in
            let record = snapshot(asset)
            current[record.id] = record
            if record.id != plan.keeper.id && asset.canPerform(.delete) {
                deletable.insert(record.id)
                targets.append(asset)
            }
        }
        try plan.verify(current: current, deletable: deletable)
        try Task.checkCancellation()
        guard hasAccess else { throw PhotoReviewError.permission }
        let confirmed = targets as NSArray
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(confirmed)
        }
    }
}
