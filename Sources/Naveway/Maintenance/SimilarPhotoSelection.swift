import Foundation

struct SimilarPhotoSelection: Identifiable, Sendable {
    let id = UUID()
    let report: SimilarPhotoReport
    private var keepers: [URL: InventoryItem] = [:]
    private var candidates: [URL: ReviewedPhotoMove] = [:]
    private(set) var selected: Set<URL> = []
    var selectedBytes: Int64 { selected.reduce(0) { $0 + (candidates[$1]?.moving.bytes ?? 0) } }

    init(_ report: SimilarPhotoReport) {
        self.report = report
        for group in report.groups {
            updateKeeper(report.suggestedKeeper(in: group), in: group)
        }
    }

    func keeper(in group: DuplicateGroup) -> InventoryItem {
        keepers[group.id] ?? group.files[0]
    }

    func canSelect(_ item: InventoryItem) -> Bool {
        candidates[item.id]?.moving == item
    }

    mutating func keep(_ item: InventoryItem, in group: DuplicateGroup) {
        guard group.files.contains(item), keeper(in: group) != item,
              report.groups.contains(where: { $0.files == group.files }) else { return }
        updateKeeper(item, in: group)
    }

    private mutating func updateKeeper(_ item: InventoryItem, in group: DuplicateGroup) {
        keepers[group.id] = item
        for file in group.files {
            selected.remove(file.id)
            candidates.removeValue(forKey: file.id)
        }
        // Two variants of the same original can differ substantially from each other.
        let matches = report.directMatches(for: item, in: group)
        for file in matches.files where file.identity != item.identity {
            guard let pair = SimilarPhotoComparison(item: item, group: DuplicateGroup(files: [item, file])) else { continue }
            candidates[file.id] = ReviewedPhotoMove(pair: pair, moving: file, keeping: item)
        }
    }

    mutating func select(_ item: InventoryItem, enabled: Bool) {
        guard canSelect(item) else { return }
        if enabled { selected.insert(item.id) } else { selected.remove(item.id) }
    }

    mutating func smartSelect() { selected = Set(candidates.keys) }
    mutating func clear() { selected.removeAll() }

    func review() -> SimilarPhotoCleanup? {
        guard !selected.isEmpty else { return nil }
        let entries = report.groups.flatMap(\.files).compactMap { item in
            selected.contains(item.id) ? candidates[item.id] : nil
        }
        guard entries.count == selected.count,
              entries.allSatisfy({ !selected.contains($0.keeping.id) }) else { return nil }
        return SimilarPhotoCleanup(entries: entries, folders: report.folders)
    }
}

struct SimilarPhotoCleanup: Identifiable, Sendable {
    let id = UUID()
    let entries: [ReviewedPhotoMove]
    let folders: ComparisonFolders
    var bytes: Int64 { entries.reduce(0) { $0 + $1.moving.bytes } }

    fileprivate init(entries: [ReviewedPhotoMove], folders: ComparisonFolders) {
        self.entries = entries
        self.folders = folders
    }

    @MainActor func move(journal: TrashRecoveryJournal = .local,
                         trash: (@Sendable (URL) throws -> Void)? = nil) async -> ReviewedTrash.Result {
        await ReviewedTrash.move(entries, context: { folders }, reviewedItem: { $0.moving }, verify: { pair, roots in
            _ = try SimilarPhotoPreview.checkedURL(pair.keeping, in: roots)
            _ = try SimilarPhotoPreview.checkedURL(pair.moving, in: roots)
        }, journal: journal, trash: trash)
    }
}
