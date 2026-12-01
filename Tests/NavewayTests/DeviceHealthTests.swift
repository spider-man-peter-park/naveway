import Foundation
import Testing
@testable import Naveway

struct DeviceHealthTests {
    @Test func notificationOnlyOnObservedIdleToBusyTransition() {
        var detector = ActivityTransitions()
        var mic = CaptureDeviceActivity(id: "mic-1", name: "Microphone", kind: "Microphone", busyInAnotherApp: true)
        #expect(detector.accept([mic]).isEmpty)
        mic.busyInAnotherApp = false
        #expect(detector.accept([mic]).isEmpty)
        mic.busyInAnotherApp = true
        #expect(detector.accept([mic]) == [mic])
        #expect(detector.accept([mic]).isEmpty)
        #expect(detector.accept([]).isEmpty)
        #expect(detector.accept([mic]).isEmpty)
    }

    @Test func networkQualityPreservesUnavailableReadingsAndUsesDecimalMbps() throws {
        let report = try NetworkQualityReading.decode(Data(#"{"dl_throughput":12000000,"ul_throughput":4000000,"base_rtt":18.2,"dl_responsiveness":0,"ul_responsiveness":-1}"#.utf8))
        #expect(report.downMbps == 12 && report.upMbps == 4)
        #expect(report.idleLatency == 18.2 && report.downRPM == 0 && report.upRPM == nil)
        #expect(throws: NetworkQualityReading.Failure.self) { try NetworkQualityReading.decode(Data("{}".utf8)) }
    }

    @Test func unavailableAndInvalidBatteryReadingsRemainUnknown() {
        #expect(PowerReading.charge(current: 4200, maximum: 5000) == 84)
        #expect(PowerReading.charge(current: 0, maximum: 100) == 0)
        #expect(PowerReading.charge(current: 5, maximum: 0) == nil)
        #expect(PowerReading.charge(current: 101, maximum: 100) == nil)
    }
}
