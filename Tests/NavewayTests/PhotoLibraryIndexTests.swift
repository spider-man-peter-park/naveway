import Foundation
import Testing
@testable import Naveway

struct PhotoLibraryIndexTests {
    private func asset(_ id: String, modified: Date? = Date(timeIntervalSinceReferenceDate: 12)) -> LibraryPhoto {
        .init(id: id, modified: modified, created: nil, width: 80, height: 40)
    }
    private func sig(_ hash: UInt64, color: Int = 12, aspect: Double = 2) -> PhotoSignature {
        .init(difference: hash, aspect: aspect, color: [color,color,color], blockColors: [Int](repeating: color, count: 12))
    }

    @Test func sixBandsFindAllFiveBitDifferencesAndRejectDifferentPictures() throws {
        let db = try PhotoLibraryIndex()
        let fiveBits = (0..<5).reduce(UInt64(0)) { $0 | (UInt64(1) << (11 * $1)) }
        try db.transaction {
            try db.insert(asset("keeper"), signature: sig(0))
            try db.insert(asset("five bits"), signature: sig(fiveBits))
            try db.insert(asset("six bits"), signature: sig(fiveBits | (1 << 55)))
            try db.insert(asset("other color"), signature: sig(0, color: 210))
            try db.insert(asset("portrait"), signature: sig(0, aspect: 0.5))
        }
        let groups = try db.groups()
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.keeper == asset("keeper") && group.count == 2)
        #expect(try db.members(group) == [asset("five bits")])
    }

    @Test func memberPaginationKeepsTheReferencePhotoOutOfEveryPage() throws {
        let db = try PhotoLibraryIndex()
        try db.transaction {
            for i in 0..<2100 { try db.insert(asset(String(format: "%04d",i)), signature: sig(.max)) }
        }
        let group = try #require(db.groups().first)
        #expect(group.count == 2100)
        let page = try db.members(group)
        let next = try db.members(group, after: try #require(page.last?.id))
        #expect(page.count == 30 && next.count == 30)
        #expect(Set(page.map(\.id)).isDisjoint(with: next.map(\.id)))
        #expect(!page.contains(group.keeper))
        #expect(try db.members(group, limit: 100000).count == 100)
    }

    @Test func photoReviewCannotUseTheSameGroupNumberFromAnotherScan() throws {
        let original = try PhotoLibraryIndex()
        let rescan = try PhotoLibraryIndex()
        try original.transaction {
            try original.insert(asset("keeper"), signature: sig(0))
            try original.insert(asset("previous"), signature: sig(0))
        }
        try rescan.transaction {
            try rescan.insert(asset("keeper"), signature: sig(0))
            try rescan.insert(asset("different"), signature: sig(0))
        }
        let old = try #require(original.groups().first)
        let new = try #require(rescan.groups().first)
        #expect(old.id == new.id && old.keeper == new.keeper)
        #expect(throws: PhotoReviewError.changed) { try rescan.members(old) }
        #expect(throws: PhotoReviewError.changed) { try original.members(new) }
        #expect(try rescan.members(new).map(\.id) == ["different"])
        #expect(try original.members(old).map(\.id) == ["previous"])
    }

    @Test func repeatedNextClicksCannotSkipTheLastPhotosOrChangePagesBeforeTheRowsArrive() throws {
        let db = try PhotoLibraryIndex()
        try db.transaction {
            for i in 0...62 { try db.insert(asset(String(format: "%03d", i)), signature: sig(0)) }
        }
        let group = try #require(db.groups().first)
        var pages = PhotoPageCursor(first: "", loadFirst: true)
        var ids = Set<String>()
        for number in 1...3 {
            let load = try #require(pages.request)
            let photos = try db.members(group, after: load.after)
            let loaded = pages.finish(load, success: true)
            #expect(loaded)
            #expect(pages.number == number)
            #expect(photos.count == (number == 3 ? 2 : 30))
            ids.formUnion(photos.map(\.id))
            if pages.number * 30 < group.count - 1 {
                for _ in 0..<3 { pages.next(after: photos.last?.id) }
                let next = try #require(pages.request)
                pages.previous()
                #expect(pages.request == next)
                #expect(pages.number == number && !pages.canGoBack)
            }
        }
        #expect(ids.count == 62 && !ids.contains(group.keeper.id))
        #expect(!pages.loading && pages.canGoBack)
    }

    @Test func failedOrReplacedPageReadsCannotCommitAnOldPosition() throws {
        var pages = PhotoPageCursor(first: Int64(0))
        pages.next(after: 12)
        let first = try #require(pages.request)
        let failed = pages.finish(first, success: false)
        #expect(failed)
        #expect(pages.number == 1 && !pages.canGoBack)
        pages.next(after: 12)
        let retry = try #require(pages.request)
        let late = pages.finish(first, success: true)
        #expect(!late && pages.request == retry)
        let retried = pages.finish(retry, success: true)
        #expect(retried)
        #expect(pages.number == 2)
        pages.next(after: 12)
        #expect(!pages.loading)
        pages.previous()
        let back = try #require(pages.request)
        let returned = pages.finish(back, success: true)
        #expect(back.after == 0 && returned)
        #expect(pages.number == 1)
        pages.next(after: 12)
        let old = try #require(pages.request)
        pages = PhotoPageCursor(first: 0)
        pages.next(after: 12)
        let stale = pages.finish(old, success: true)
        #expect(!stale)
        #expect(pages.loading && pages.number == 1)
    }

    @Test func previewRechecksLimitedSelectionAndRevisionAfterReading() async throws {
        let expected = asset("kept")
        for mode in ["unchanged", "revoked", "excluded", "edited"] {
            var allowed = true
            var visible: LibraryPhoto? = expected
            var fetches = 0
            do {
                let preview = try await PhotoLibraryScan.preview(for: expected, allowed: { allowed },
                    fetch: { fetches += 1; return visible }, describe: { $0 }) { _ in
                    await Task.yield()
                    switch mode {
                    case "revoked": allowed = false
                    case "excluded": visible = nil
                    case "edited": visible = asset("kept", modified: Date(timeIntervalSinceReferenceDate: 15))
                    default: break
                    }
                    return "preview"
                }
                #expect(mode == "unchanged" && preview == "preview")
            } catch PhotoReviewError.permission {
                #expect(mode == "revoked")
            } catch PhotoReviewError.changed {
                #expect(mode == "edited" || mode == "excluded")
            }
            #expect(fetches == (mode == "revoked" ? 1 : 2))
        }
    }

    @Test func cancellationBeforeOrDuringPreviewNeverReturnsPhotoData() async throws {
        let expected = asset("kept")
        for before in [true, false] {
            let task = Task {
                var reads = 0
                if before { withUnsafeCurrentTask { $0?.cancel() } }
                do {
                    _ = try await PhotoLibraryScan.preview(for: expected, allowed: { true },
                        fetch: { expected }, describe: { $0 }) { _ in
                        reads += 1
                        withUnsafeCurrentTask { $0?.cancel() }
                        return "preview"
                    }
                    Issue.record("Cancelled preview produced an image")
                } catch is CancellationError {}
                return reads
            }
            let reads = try await task.value
            #expect(reads == (before ? 0 : 1))
        }
    }

    @Test func interruptedBatchRollsBack() throws {
        let db = try PhotoLibraryIndex()
        try db.transaction { try db.insert(asset("keeper"), signature: sig(1)) }
        #expect(throws: CancellationError.self) {
            try db.transaction {
                try db.insert(asset("partial"), signature: sig(1))
                throw CancellationError()
            }
        }
        #expect(try db.groups().isEmpty)
        try db.transaction { try db.insert(asset("retry"), signature: sig(1)) }
        let group = try #require(db.groups().first)
        #expect(try db.members(group) == [asset("retry")])
    }

    @Test func deletionRequiresReviewedAndUnchangedMembersAndAVisibleKeeper() throws {
        let keeper = asset("ref"), duplicate = asset("similar")
        #expect(throws: PhotoReviewError.self) {
            try PhotoDeletionPlan(keeper: keeper, members: [duplicate], selectedIDs: [])
        }
        #expect(throws: PhotoReviewError.self) {
            try PhotoDeletionPlan(keeper: keeper, members: [keeper,duplicate], selectedIDs: [keeper.id])
        }
        #expect(throws: PhotoReviewError.self) {
            try PhotoDeletionPlan(keeper: keeper, members: [duplicate], selectedIDs: ["unreviewed"])
        }
        let plan = try PhotoDeletionPlan(keeper: keeper, members: [duplicate], selectedIDs: [duplicate.id])
        try plan.verify(current: [keeper.id: keeper, duplicate.id: duplicate], deletable: [duplicate.id])
        #expect(throws: PhotoReviewError.self) { try plan.verify(current: [duplicate.id: duplicate], deletable: [duplicate.id]) }
        #expect(throws: PhotoReviewError.self) {
            try plan.verify(current: [keeper.id: keeper, duplicate.id: asset(duplicate.id, modified: nil)], deletable: [duplicate.id])
        }
        #expect(throws: PhotoReviewError.self) { try plan.verify(current: [keeper.id: keeper, duplicate.id: duplicate], deletable: []) }
    }
}
