import Testing
@testable import Naveway

struct MonitorDemandTests {
    @Test func eachConsumerStartsSamplingAndClosingLastConsumerStopsIt() {
        for source in [\MonitorDemand.page, \.hud, \.menu, \.alerts] {
            var demand = MonitorDemand()
            #expect(!demand.samples)
            demand[keyPath: source] = true
            #expect(demand.samples)
            demand.paused = true
            #expect(!demand.samples)
            demand.paused = false
            demand[keyPath: source] = false
            #expect(!demand.samples)
        }
    }
}
