import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct MonitorDemandTests {
    @Test func hardwareMenuUsesFreshSnapshotsAndIndependentLabelControls() throws {
        let sampledAt = Date(timeIntervalSince1970: 1_000)
        let snapshot = SystemMetricsSnapshot(sampledAt: sampledAt, cpuUsagePercent: 27,
                                             networkUploadBytesPerSecond: 1500, networkDownloadBytesPerSecond: 3200)
        var style = DisplayOptions()
        style.cpuDisplay.showIcon = false
        style.cpuDisplay.showLabel = false
        style.showNetworkDownload = false
        let cpu = try #require(MonitorReadout.cpu.item(snapshot: snapshot, appearance: style, now: sampledAt))
        #expect(cpu.systemValue == "27%")
        #expect(cpu.symbolName == nil)
        #expect(cpu.systemLabel == nil)
        let network = try #require(MonitorReadout.network.item(snapshot: snapshot, appearance: style, now: sampledAt))
        #expect(network.networkUploadValue != nil)
        #expect(network.networkDownloadValue == nil)

        let stale = try #require(MonitorReadout.cpu.item(snapshot: snapshot, appearance: style,
                                                        now: sampledAt.addingTimeInterval(11)))
        #expect(stale.systemValue == "—")
    }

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
