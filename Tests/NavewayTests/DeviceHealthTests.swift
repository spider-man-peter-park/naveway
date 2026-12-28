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

    @Test func networkQualitySupportsCombinedAndDirectionalResponsivenessWithoutDuplicatingThem() throws {
        let combined = try NetworkQualityReading.decode(Data(#"{"responsiveness":138.25,"error_code":0}"#.utf8))
        #expect(combined.rpm == 138.25 && combined.issue == nil)
        #expect(combined.downRPM == nil && combined.upRPM == nil)
        let split = try NetworkQualityReading.decode(Data(#"{"ul_responsiveness":12,"dl_responsiveness":20}"#.utf8))
        #expect(split.rpm == nil && split.downRPM == 20 && split.upRPM == 12)
    }

    @Test func networkQualityReportsMeasurementErrorsEvenWhenTheCommandSucceeds() throws {
        typealias Failure = NetworkQualityReading.Failure
        #expect(throws: Failure.measurement(1000)) {
            try NetworkQualityReading.decode(Data(#"{"error_domain":"NetworkQualityErrorDomain","error_code":1000}"#.utf8))
        }
        #expect(throws: Failure.exited(3)) { try NetworkQualityReading.decode(Data(), status: 3) }
        #expect(throws: Failure.output) { try NetworkQualityReading.decode(Data("bad".utf8)) }
        #expect(throws: Failure.output) {
            try NetworkQualityReading.decode(Data(#"{"base_rtt":true,"responsiveness":false,"error_code":true}"#.utf8))
        }
    }

    @Test func networkQualityPreservesValidPartialMeasurementsWithTheReportedError() throws {
        let data = Data(#"{"dl_throughput":2000000,"ul_throughput":-1,"base_rtt":false,"error_code":-1009}"#.utf8)
        let partial = try NetworkQualityReading.decode(data, status: 1)
        #expect(partial.downMbps == 2 && partial.upMbps == nil && partial.idleLatency == nil)
        #expect(partial.issue == .measurement(-1009))
        let other = try NetworkQualityReading.decode(Data(#"{"base_rtt":0}"#.utf8), status: 2)
        #expect(other.idleLatency == 0 && other.issue == .exited(2))
    }

    @Test func cancellingNetworkQualityStopsItsProcessAndAllowsAnotherMeasurement() async throws {
        let runner = NetworkQualityRun()
        let wait = Process()
        wait.executableURL = URL(fileURLWithPath: "/bin/sleep")
        wait.arguments = ["5"]
        let pending = Task { try await runner.collect(wait) }
        defer { pending.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !wait.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(wait.isRunning)
        pending.cancel()
        let next = Process()
        next.executableURL = URL(fileURLWithPath: "/bin/echo")
        next.arguments = [#"{"responsiveness":390}"#]
        let reading = try await runner.collect(next)
        #expect(reading.rpm == 390 && reading.issue == nil)
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(!wait.isRunning && wait.terminationReason == .uncaughtSignal)
    }

    @Test func unavailableAndInvalidBatteryReadingsRemainUnknown() {
        #expect(PowerReading.charge(current: 4200, maximum: 5000) == 84)
        #expect(PowerReading.charge(current: 0, maximum: 100) == 0)
        #expect(PowerReading.charge(current: 5, maximum: 0) == nil)
        #expect(PowerReading.charge(current: 101, maximum: 100) == nil)
    }
}
