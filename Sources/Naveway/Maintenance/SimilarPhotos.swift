import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PhotoSignature: Sendable {
    let difference: UInt64
    let aspect: Double
    let color: [Int]
    let blockColors: [Int]

    func resembles(_ other: Self) -> Bool {
        abs(log(aspect / other.aspect)) < 0.12
            && (difference ^ other.difference).nonzeroBitCount <= 5
            && zip(color, other.color).allSatisfy { abs($0.0 - $0.1) <= 24 }
            && zip(blockColors, other.blockColors).allSatisfy { abs($0.0 - $0.1) <= 36 }
    }
}

struct SimilarPhotoReport: Sendable {
    let folders: ComparisonFolders
    let skipped: Int
    let exclusions: FolderScanExclusions
    let firstDenied: URL?
    let groups: [DuplicateGroup]
    let limited: Bool
    private let signatures: [InventoryItem.Identity: PhotoSignature]

    private let pixels: [InventoryItem.Identity: Double]

    func suggestedKeeper(in group: DuplicateGroup) -> InventoryItem {
        // Prefer quality first, then an original name. Remaining ties keep stable path order.
        group.files.max {
            let lhs = (pixels[$0.identity, default: 0], $0.bytes)
            let rhs = (pixels[$1.identity, default: 0], $1.bytes)
            if lhs != rhs { return lhs < rhs }
            return DuplicateGroup.hasCopySuffix($0.url) && !DuplicateGroup.hasCopySuffix($1.url)
        } ?? group.files[0]
    }

    // Resemblance to the first member does not imply that two variants resemble each other.
    func directMatches(for item: InventoryItem, in group: DuplicateGroup) -> DuplicateGroup {
        guard group.files.contains(item), let selected = signatures[item.identity] else { return DuplicateGroup(files: [item]) }
        return DuplicateGroup(files: group.files.filter { candidate in
            guard let signature = signatures[candidate.identity] else { return false }
            return selected.resembles(signature)
        })
    }

    static func scan(_ root: URL) throws -> Self {
        try scan(in: ComparisonFolders([root]))
    }

    static func scan(in folders: ComparisonFolders) throws -> Self {
        guard !folders.items.isEmpty else { throw ComparisonFolders.Failure.invalid }
        let keys: [URLResourceKey] = [.contentTypeKey]
        var signatures: [(item: InventoryItem, signature: PhotoSignature)] = []
        var pixels: [InventoryItem.Identity: Double] = [:]
        var identities: Set<InventoryItem.Identity> = []
        var limited = false
        var skipped = 0
        var exclusions = FolderScanExclusions()
        var firstDenied: URL?
        func skip(_ url: URL, _ error: Error) {
            skipped += 1
            if firstDenied == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                firstDenied = url
            }
        }
        search: for folder in folders.items {
            try Task.checkCancellation()
            try folders.verifyRoot(folder)
            guard let walk = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                    skip(url, error)
                    return !Task.isCancelled
                }) else {
                throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: folder.url.path])
            }
            for case let url as URL in walk {
                try Task.checkCancellation()
                do {
                    guard let info = try InventoryItem.attributes(at: url),
                          let item = InventoryItem(url: url, directory: false, info: info),
                          let type = try url.resourceValues(forKeys: Set(keys)).contentType,
                          type.conforms(to: .image) else { continue }
                    try folders.checks.check(url, under: folder.url, info: info)
                    guard identities.insert(item.identity).inserted else { continue }
                    if signatures.count == 1_500 { limited = true; break search }
                    let signature = try autoreleasepool {
                        let preview = try SimilarPhotoPreview.load(item, in: folders, maxPixels: 128)
                        pixels[item.identity] = Double(preview.width) * Double(preview.height)
                        return PhotoSignature.make(from: preview.image)
                    }
                    if let signature { signatures.append((item, signature)) }
                    else { skipped += 1 }
                } catch is CancellationError { throw CancellationError() }
                catch let reason as FolderScanExclusions.Reason { exclusions.record(reason) }
                catch { skip(url, error) }
            }
        }
        try Task.checkCancellation()
        for folder in folders.items { try folders.verifyRoot(folder) }
        signatures.sort { $0.item.url.path < $1.item.url.path }
        var indexGroups: [[Int]] = []
        for (index, entry) in signatures.enumerated() {
            try Task.checkCancellation()
            if let groupIndex = indexGroups.firstIndex(where: {
                entry.signature.resembles(signatures[$0[0]].signature)
            }) {
                indexGroups[groupIndex].append(index)
            } else {
                indexGroups.append([index])
            }
        }
        let groups = indexGroups.filter { $0.count > 1 }
            .map { DuplicateGroup(files: $0.map { signatures[$0].item }) }
        return Self(folders: folders, skipped: skipped, exclusions: exclusions, firstDenied: firstDenied, groups: groups, limited: limited,
                    signatures: Dictionary(uniqueKeysWithValues:
            signatures.map { ($0.item.identity, $0.signature) }), pixels: pixels)
    }

    static func verifyMove(_ item: InventoryItem, from group: DuplicateGroup, in root: URL) throws {
        try verifyMove(item, from: group, in: ComparisonFolders([root]))
    }

    static func verifyMove(_ item: InventoryItem, from group: DuplicateGroup, in folders: ComparisonFolders) throws {
        _ = try SimilarPhotoPreview.checkedURL(item, in: folders)
        guard group.files.contains(item), group.files.contains(where: { other in
            other.identity != item.identity && (try? SimilarPhotoPreview.checkedURL(other, in: folders)) != nil
        }) else {
            throw SimilarPhotoPreview.Failure.groupChanged
        }
    }
}

extension PhotoSignature {
    static func make(from thumbnail: CGImage) -> Self? {
        guard let context = CGContext(data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 36,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func luminance(_ offset: Int) -> Int {
            3 * Int(pixels[offset]) + 6 * Int(pixels[offset + 1]) + Int(pixels[offset + 2])
        }
        var hash: UInt64 = 0
        for row in 0..<8 {
            for column in 0..<8 {
                let offset = row * 36 + column * 4
                if luminance(offset) > luminance(offset + 4) { hash |= UInt64(1) << (row * 8 + column) }
            }
        }
        let colors = (0..<3).map { channel in
            (0..<72).reduce(0) { $0 + Int(pixels[$1 * 4 + channel]) } / 72
        }
        var blocks: [Int] = []
        for rows in [0..<4, 4..<8] {
            for columns in [0..<4, 4..<9] {
                var totals = [0, 0, 0]
                for row in rows {
                    for column in columns {
                        let offset = row * 36 + column * 4
                        for channel in totals.indices {
                            totals[channel] += Int(pixels[offset + channel])
                        }
                    }
                }
                blocks.append(contentsOf: totals.map { $0 / (rows.count * columns.count) })
            }
        }
        return PhotoSignature(difference: hash, aspect: Double(thumbnail.width) / Double(thumbnail.height),
                              color: colors, blockColors: blocks)
    }
}

struct SimilarPhotosView: View {
    enum Source: Sendable {
        case folder(URL)
        case folders(ComparisonFolders)

        func scan() throws -> SimilarPhotoReport {
            switch self {
            case .folder(let root): try SimilarPhotoReport.scan(root)
            case .folders(let selection): try SimilarPhotoReport.scan(in: selection)
            }
        }
    }

    let source: Source
    @Binding var trashReceipts: [TrashRecovery.Receipt]
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var initialSelection: SimilarPhotoSelection?
    @ViewState private var review: SimilarPhotoCleanup?
    @ViewState private var needsRefresh = false
    @ViewState private var error: String?
    @ViewState private var denied: URL?
    @ViewState private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Similar Photos").font(.title2.bold())
            Text("Compare similar photos before moving any to Trash. Photos can differ in important details.")
                .foregroundStyle(.secondary)
            if let denied {
                StorageAccessNotice(folder: denied, excluded: 1, showsPathCount: true)
            } else if let error {
                Text(LocalizedStringKey(error))
            } else if let initialSelection {
                let report = initialSelection.report
                if report.limited { Text("The scan stopped after 1,500 readable photos.") }
                if let folder = report.firstDenied {
                    StorageAccessNotice(folder: folder, excluded: 1, showsPathCount: true)
                }
                FolderScanNotice(exclusions: report.exclusions)
                if report.skipped > 0 {
                    Text("\(report.skipped) unreadable items skipped.").font(.callout).foregroundStyle(.secondary)
                }
                if report.groups.isEmpty && (report.skipped > 0 || !report.exclusions.isEmpty || report.limited) {
                    Text("No matches in the photos Naveway could compare.")
                } else if report.groups.isEmpty {
                    ContentUnavailableView("No similar photos found", systemImage: "photo.on.rectangle")
                } else {
                    SimilarPhotoResults(selection: initialSelection, review: { review = $0 },
                                        onTrashReceipt: { trashReceipts.append($0) }, onChange: refresh)
                        .id(initialSelection.id)
                }
            } else {
                ProgressView("Comparing photos…")
            }
            HStack {
                Button("Rescan", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(initialSelection == nil && error == nil && denied == nil)
                if !trashReceipts.isEmpty {
                    TrashRecoveryButton(receipts: $trashReceipts) { _ in refresh() }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 640, minHeight: 430)
        .navewaySheet(item: $review, onDismiss: {
            if needsRefresh { needsRefresh = false; refresh() }
        }) { batch in
            SimilarPhotoConfirmation(review: batch) { receipts in
                trashReceipts.append(contentsOf: receipts)
                needsRefresh = true
            } onRestored: { ids in
                trashReceipts.removeAll { ids.contains($0.id) }
            }
        }
        .task(id: revision) {
            initialSelection = nil
            error = nil
            denied = nil
            let work = Task.detached(priority: .utility) { [source] in SimilarPhotoSelection(try source.scan()) }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { initialSelection = result }
            } catch {
                guard !Task.isCancelled else { return }
                let details = error as NSError
                if SharedStorageReading.failureState(details) == .permissionDenied,
                   let path = details.userInfo[NSFilePathErrorKey] as? String {
                    denied = URL(fileURLWithPath: path)
                } else { self.error = error.localizedDescription }
            }
        }
    }

    private func refresh() {
        revision += 1
        onChange()
    }
}
