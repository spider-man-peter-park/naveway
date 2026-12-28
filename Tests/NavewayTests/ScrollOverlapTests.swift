import Testing
@testable import Naveway

struct ScrollOverlapTests {
    @Test func matchesExhaustiveSearchAcrossShiftsAndRepeatedBorders() throws {
        for period in [1, 3, 4, 5, 11, 16, 31, 45, 79] {
            let lines = (0..<160).map { UInt64($0 % period) }
            let previous = Array(lines.prefix(80))
            for offset in 0..<80 {
                let next = Array(lines[offset..<(offset + 80)])
                let matches = (20..<80).filter { length in
                    previous != next && previous.suffix(length).elementsEqual(next.prefix(length))
                        && Set(next.prefix(length)).count >= 4
                }
                if matches.count > 1 {
                    #expect(throws: ScrollStitch.StitchError.overlap) { try ScrollOverlap.length(previous, next) }
                } else {
                    #expect(try ScrollOverlap.length(previous, next) == matches.first)
                }
            }
        }
    }

    @Test func findsShiftAndRejectsNoMotionAndRepeatingContent() throws {
        let old = Array(UInt64(0)..<40)
        let next = Array(UInt64(19)..<59)
        #expect(try ScrollOverlap.length(old, next) == 21)
        #expect(try ScrollOverlap.length(old, old) == nil)
        #expect(try ScrollOverlap.length(old, Array(UInt64(200)..<240)) == nil)
        let repeating = (0..<40).map { UInt64($0 % 5) }
        let shifted = (1...40).map { UInt64($0 % 5) }
        #expect(throws: ScrollStitch.StitchError.overlap) { try ScrollOverlap.length(repeating, shifted) }
    }
}
