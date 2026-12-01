import Testing
@testable import Naveway

struct ScrollOverlapTests {
    @Test func findsShiftAndRejectsNoMotionAndRepeatingContent() {
        let old = Array(UInt64(0)..<40)
        let next = Array(UInt64(19)..<59)
        #expect(ScrollOverlap.length(old, next) == 21)
        #expect(ScrollOverlap.length(old, old) == nil)
        #expect(ScrollOverlap.length(old, Array(UInt64(200)..<240)) == nil)
        let repeating = (0..<40).map { UInt64($0 % 5) }
        let shifted = (1...40).map { UInt64($0 % 5) }
        #expect(ScrollOverlap.length(repeating, shifted) == nil)
    }
}
