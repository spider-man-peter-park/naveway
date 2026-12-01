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
