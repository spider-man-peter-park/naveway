import Foundation

extension DuplicateGroup {
    // A suggestion never checks a box. Only an explicit user action selects files.
    var suggestedKeeper: InventoryItem {
        let originals = files.filter { !Self.hasCopySuffix($0.url) }
        let eligible = originals.isEmpty ? files : originals
        // Compare creation dates only when the modification dates tie. The first
        // path in scan order wins if both timestamps match.
        return eligible.max {
            ($0.modifiedSeconds, $0.modifiedNanoseconds, $0.created)
                < ($1.modifiedSeconds, $1.modifiedNanoseconds, $1.created)
        }!
    }

    static func hasCopySuffix(_ url: URL) -> Bool {
        var stem = url.deletingPathExtension()
        if stem.pathExtension.lowercased() == "tar" {
            switch url.pathExtension.lowercased() {
            case "gz", "bz2", "xz", "zst", "z", "lz", "lz4", "lzma", "br": stem.deletePathExtension()
            default: break
            }
        }
        let name = stem.lastPathComponent
        if name.hasSuffix("的副本") { return true }
        guard let split = name.lastIndex(where: { $0.isWhitespace || $0 == "-" || $0 == "_" }),
              split != name.startIndex else { return false }
        let suffix = name[name.index(after: split)...]
        if suffix.lowercased() == "copy" || suffix == "副本" || suffix == "拷贝" { return true }
        // Finder and browsers append a space before a copy number. Keep chapter-2 and IMG_1234 intact.
        guard name[split].isWhitespace else { return false }
        let digits = suffix.first == "(" && suffix.last == ")" ? suffix.dropFirst().dropLast() : suffix
        return !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
    }
}

struct DuplicateFilters: Equatable {
    static let kinds: [LargeFileKind] = [.all, .audio, .videos, .documents, .images, .other]
    var kind = LargeFileKind.all
    var query = ""

    func apply(to report: DuplicateReport) -> DuplicateReport {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind != .all || !search.isEmpty else { return report }
        var types: [String: LargeFileKind] = [:]
        var result = report
        // Match both conditions on one path and keep all its peers visible for comparison.
        result.groups = report.groups.filter { group in
            group.files.contains { file in
                guard search.isEmpty || file.url.path.localizedStandardContains(search) else { return false }
                guard kind != .all else { return true }
                let ext = file.url.pathExtension.lowercased()
                let type = types[ext] ?? LargeFileKind.classify(ext)
                types[ext] = type
                return (type == .installers ? .other : type) == kind
            }
        }
        return result
    }
}

struct DuplicateSelection {
    struct Choice {
        let item: InventoryItem
        let bytes: Int64
    }

    private var keepers: [URL: InventoryItem] = [:]
    private(set) var selected: [URL: Choice] = [:]
    var selectedBytes: Int64 { selected.values.reduce(0) { $0 + $1.bytes } }
    private let report: DuplicateReport
    private(set) var visible: DuplicateReport
    private var visibleGroups: [URL: DuplicateGroup] = [:]
    var filters = DuplicateFilters() {
        didSet {
            guard filters != oldValue else { return }
            clear()
            visible = filters.apply(to: report)
            visibleGroups.removeAll(keepingCapacity: true)
            for group in visible.groups { visibleGroups[group.id] = group }
        }
    }

    var totalCopies: Int { visible.groups.reduce(0) { $0 + $1.files.count - 1 } }

    init(_ report: DuplicateReport) {
        self.report = report
        visible = report
        for group in report.groups {
            keepers[group.id] = group.suggestedKeeper
            visibleGroups[group.id] = group
        }
    }

    // A delayed list action can outlive a filter or rescan. The first path
    // identifies a group in SwiftUI but does not identify a version of its files.
    private func isVisible(_ group: DuplicateGroup) -> Bool {
        !group.files.isEmpty && visibleGroups[group.id] == group
    }

    private func isCurrent(_ candidate: DuplicateReport) -> Bool {
        candidate.folders.items == visible.folders.items && candidate.groups == visible.groups
    }

    func keeper(in group: DuplicateGroup) -> InventoryItem {
        keepers[group.id] ?? group.files[0]
    }

    mutating func keep(_ item: InventoryItem, in group: DuplicateGroup) {
        guard isVisible(group), group.files.contains(item) else { return }
        keepers[group.id] = item
        selected.removeValue(forKey: item.id)
    }

    mutating func select(_ item: InventoryItem, in group: DuplicateGroup, enabled: Bool) {
        guard isVisible(group), item.id != keeper(in: group).id, group.files.contains(item) else { return }
        selected[item.id] = enabled ? Choice(item: item, bytes: group.bytesPerCopy) : nil
    }

    func allCopiesSelected(in group: DuplicateGroup) -> Bool {
        let protected = keeper(in: group)
        return group.files.allSatisfy { $0.id == protected.id || selected[$0.id] != nil }
    }

    mutating func selectCopies(in group: DuplicateGroup, enabled: Bool) {
        guard isVisible(group) else { return }
        let protected = keeper(in: group)
        for item in group.files where item.id != protected.id {
            selected[item.id] = enabled ? Choice(item: item, bytes: group.bytesPerCopy) : nil
        }
    }

    mutating func selectCopies(in report: DuplicateReport) {
        guard isCurrent(report) else { return }
        selected.removeAll()
        for group in report.groups { selectCopies(in: group, enabled: true) }
    }

    mutating func clear() { selected.removeAll() }

    func review(in report: DuplicateReport, root: URL? = nil) -> DuplicateCleanup? {
        guard isCurrent(report) else { return nil }
        if let root {
            guard report.folders.items.count == 1,
                  report.folders.items.first?.url.path == InventoryItem.physicalSystemPath(root).path else { return nil }
        }
        guard !selected.isEmpty else { return nil }
        var entries: [DuplicateCleanup.Entry] = []
        for group in report.groups {
            let protected = keeper(in: group)
            guard let digest = group.digest, group.files.contains(protected), selected[protected.id] == nil else { return nil }
            for item in group.files where selected[item.id]?.item == item && selected[item.id]?.bytes == group.bytesPerCopy {
                entries.append(.init(item: item, keeper: protected, digest: digest))
            }
        }
        guard entries.count == selected.count else { return nil }
        return DuplicateCleanup(folders: report.folders, entries: entries)
    }
}

struct DuplicateCleanup: Identifiable, Sendable {
    struct Entry: Identifiable, Sendable {
        let item: InventoryItem
        let keeper: InventoryItem
        let digest: FileContentDigest
        var bytes: Int64 { item.bytes + digest.resourceForkBytes }
        var id: URL { item.id }
    }

    let id = UUID()
    let folders: ComparisonFolders
    let entries: [Entry]
    var bytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }

    fileprivate init(folders: ComparisonFolders, entries: [Entry]) {
        self.folders = folders
        self.entries = entries
    }

    static func previewURL(_ item: InventoryItem, in root: URL) throws -> URL {
        try ComparisonFolders([root]).previewURL(item)
    }

    @MainActor
    func move(journal: TrashRecoveryJournal = .local,
              trash: (@Sendable (URL) throws -> Void)? = nil) async -> ReviewedTrash.Result {
        await ReviewedTrash.move(entries, context: { folders }, reviewedItem: { $0.item }, verify: { pair, folders in
            try folders.verifyForReview(pair.item)
            try folders.verifyForReview(pair.keeper)
            guard try DuplicateReport.sameContents(pair.item, pair.keeper, in: folders, matching: pair.digest) else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                    "The file contents changed after scanning. Scan again before moving these copies."])
            }
        }, journal: journal, trash: trash)
    }
}
