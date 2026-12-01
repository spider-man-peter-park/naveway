import Testing
@testable import Naveway

struct CPUThresholdTests {
    @Test func alertsOnceUntilUsageDropsBelowHysteresis() {
        var threshold = CPUThreshold()
        let sequence: [(Double?, Bool)] = [
            (nil, false), (80, true), (95, false), (nil, false),
            (78, false), (81, false), (76, false), (81, true)
        ]
        for (value, expected) in sequence {
            let alerted = threshold.update(value, limit: 80)
            #expect(alerted == expected)
        }
    }
}
