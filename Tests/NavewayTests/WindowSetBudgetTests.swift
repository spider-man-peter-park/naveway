import Testing
@testable import Naveway

struct WindowSetBudgetTests {
    @Test func checksPerEdgeAndRemainingPixelsWithoutOverflow() {
        var budget = WindowSetBudget()
        #expect(!budget.admits(width: 30_001, height: 1))
        #expect(!budget.admits(width: Int.max, height: Int.max))
        #expect(!budget.admits(width: 0, height: 1))
        let admitted = budget.record(width: 10_000, height: 4_999)
        #expect(admitted)
        #expect(budget.pixelsUsed == 49_990_000)
        let rejected = budget.record(width: 101, height: 100)
        #expect(!rejected)
        #expect(budget.pixelsUsed == 49_990_000)
        let final = budget.record(width: 100, height: 100)
        #expect(final)
        #expect(!budget.admits(width: 1, height: 1))
    }
}
