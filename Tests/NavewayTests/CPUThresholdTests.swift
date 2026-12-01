import Testing
@testable import Naveway

struct CPUThresholdTests {
    @Test func alertsOnceUntilUsageDropsBelowHysteresis() {
        var threshold = CPUThreshold()
        #expect(!threshold.update(nil, limit: 80))
        #expect(threshold.update(80, limit: 80))
        #expect(!threshold.update(95, limit: 80))
        #expect(!threshold.update(nil, limit: 80))
        #expect(!threshold.update(78, limit: 80))
        #expect(!threshold.update(81, limit: 80))
        #expect(!threshold.update(76, limit: 80))
        #expect(threshold.update(81, limit: 80))
    }
}
