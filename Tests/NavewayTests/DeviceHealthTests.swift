import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import Naveway

struct DeviceHealthTests {
    @Test func sharedMicrophonesAreMatchedByUIDAndOnlyNotifyOncePerActivation() {
        var transitions = ActivityTransitions()
        func samples(_ active: Set<String>) -> [CaptureDeviceActivity] {
            [
                .observed(uid: "input-1", name: "USB", media: .audio, reportedBusy: false, activeInputs: active),
                .observed(uid: "input-2", name: "USB", media: .audio, reportedBusy: false, activeInputs: active),
                .observed(uid: "input-1", name: "USB", media: .video, reportedBusy: false, activeInputs: active),
                .observed(uid: "other", name: "USB", media: .audio, reportedBusy: true, activeInputs: active)
            ]
        }
        let idle = samples([])
        let busy = samples(["input-1", "unknown"])
        #expect(idle.map(\.busyInAnotherApp) == [false, false, false, true])
        #expect(busy.map(\.busyInAnotherApp) == [true, false, false, true])
        #expect(transitions.accept(idle).isEmpty)
        #expect(transitions.accept(busy).map(\.id) == ["Microphone.input-1"])
        #expect(transitions.accept(busy).isEmpty)
        #expect(transitions.accept(idle).isEmpty)
        #expect(transitions.accept(busy).map(\.id) == ["Microphone.input-1"])
    }

    @Test func coreAudioFiltersOwnPlaybackAndUnavailableDevicesBeforeResolvingUIDs() {
        guard #available(macOS 14.2, *) else { return }
        var queried: [AudioObjectID] = []
        let result = ActiveMicrophoneInputs.collect(excluding: 120, read: { object, selector, scope in
            switch selector {
            case kAudioHardwarePropertyProcessObjectList:
                return [0, 10, 11, 12, 13, 14, 15, 16, 17, 18]
            case kAudioProcessPropertyIsRunningInput:
                #expect(scope == kAudioObjectPropertyScopeGlobal && object != 0)
                return object == 10 ? [0] : object == 11 ? nil : [1]
            case kAudioProcessPropertyPID:
                return [12: [120], 13: [0], 14: [UInt32.max], 15: [123], 16: [126], 17: [127]][object]
            case kAudioProcessPropertyDevices:
                #expect(scope == kAudioObjectPropertyScopeInput)
                queried.append(object)
                return object == 15 ? [0, 501, 502, 503] : object == 16 ? [501, 504] : nil
            default:
                Issue.record("Unexpected Core Audio query")
                return nil
            }
        }, uid: { id in
            #expect(id != kAudioObjectUnknown)
            return [501: "mic", 502: "", 504: "headset"][id]
        })
        #expect(queried == [15, 16, 17])
        #expect(result == ["mic", "headset"])
        let unsupported = ActiveMicrophoneInputs.collect(excluding: 120, read: { _, _, _ in nil }, uid: { _ in nil })
        #expect(unsupported.isEmpty)
    }

    @Test func repeatedDiscoveryRowsCannotDuplicateAnAlertOrRearmABusyInput() {
        let idle = CaptureDeviceActivity(id: "Microphone.A", name: "USB", kind: "Microphone", busyInAnotherApp: false)
        var busy = idle
        busy.busyInAnotherApp = true
        let camera = CaptureDeviceActivity(id: "Camera.A", name: "USB", kind: "Camera", busyInAnotherApp: false)
        var recording = camera
        recording.busyInAnotherApp = true
        var detector = ActivityTransitions()
        #expect(detector.accept([idle, idle, camera]).isEmpty)
        #expect(detector.accept([busy, busy, idle, recording]).map(\.id) == [busy.id, recording.id])
        #expect(detector.devices == [busy, recording])
        #expect(detector.accept([busy, recording, camera]).isEmpty)
        #expect(detector.accept([recording, idle]).isEmpty)
        #expect(detector.accept([recording, busy]) == [busy])
        #expect(detector.accept([]).isEmpty)
        #expect(detector.accept([busy, recording]).isEmpty)
    }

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
