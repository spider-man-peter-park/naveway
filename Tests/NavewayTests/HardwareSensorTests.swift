import Foundation
import Testing
@testable import Naveway

struct HardwareSensorTests {
    @Test func diskCacheMaintenanceChecksTheFixedCommandAndDistinguishesExitFromLaunchFailure() async throws {
        // Inspect the invocation only. Never run a cache purge from a test.
        try await DiskCacheRelease.run { process in
            #expect(process.executableURL?.path == "/usr/sbin/purge")
            #expect(process.arguments?.isEmpty != false)
            #expect(process.standardInput as? FileHandle === FileHandle.nullDevice)
            #expect(process.standardOutput as? FileHandle === FileHandle.nullDevice)
            #expect(process.standardError as? FileHandle === FileHandle.nullDevice)
            return 0
        }
        do {
            try await DiskCacheRelease.run { _ in 77 }
            Issue.record("An unsuccessful maintenance command appeared to succeed")
        } catch DiskCacheRelease.Failure.declined(let status) {
            #expect(status == 77)
        }
        await #expect(throws: CocoaError.self) {
            try await DiskCacheRelease.run { _ in throw CocoaError(.executableNotLoadable) }
        }
    }

    @Test func cancellingBeforeDiskCacheMaintenanceDoesNotStartAnyProcess() async {
        let request = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await DiskCacheRelease.run { _ in
                Issue.record("An already cancelled action tried to start maintenance")
                return 0
            }
        }
        await #expect(throws: CancellationError.self) { try await request.value }
    }

    @Test func chipProfilesUseDistinctCaseSensitiveCPUProbeKeys() {
        let m1 = CPUTemperatureKeys.keys(for: "Apple M1 Max")
        #expect(m1.count == 30)
        #expect(["Tp02", "Tp0A", "Tp0a", "Tp0O", "Tp0T", "Tp0b", "Tp0c"].allSatisfy(m1.contains))
        let ultra = CPUTemperatureKeys.keys(for: "Apple M1 Ultra")
        #expect(ultra.count == 60 && ultra.contains("Tp2c") && !m1.contains("Tp2c"))
        for (name, samples) in [("Apple M2 Pro", ["Tp0j", "Tp1h", "Te05"]),
                                ("Apple M3 Max", ["Tp0y", "Tp10", "Te0K"]),
                                ("Apple M4", ["Tp0V", "Tp0b", "Te0H"]),
                                ("Apple M5 Max", ["Tp0K", "Tp0y"])] {
            let keys = CPUTemperatureKeys.keys(for: name)
            #expect(samples.allSatisfy(keys.contains))
            #expect(Set(keys).count == keys.count)
            #expect(keys.allSatisfy { $0.utf8.count == 4 && ($0.hasPrefix("Tp") || $0.hasPrefix("Te")) })
        }
        for cpu in ["", "Intel Core", "Apple M10", "Apple"] {
            let fallback = CPUTemperatureKeys.keys(for: cpu)
            #expect(fallback.contains("TC0P") && fallback.contains("Tp16") && !fallback.contains("Tp0Y"))
        }
    }

    @Test func menuAndDetailAgreeWhenALetteredProbeIsHottest() {
        let readings = HardwareSensorValue.readings(
            temperatures: ["Tp00": 32, "Tp02": 48, "Tp0I": 54.75, "Tp0U": 54.75, "Tp0C": 0, "Tp0c": .nan],
            fans: [0: 1300.5, 1: 1320.2])
        #expect(readings.temperatures.count == 4)
        #expect(readings.hottest?.key == "Tp0I")
        #expect(readings.temperatureLabel == "55 °C")
        #expect(readings.temperatureDetail.hasPrefix("Tp0I · ") && readings.temperatureDetail.hasSuffix(" °C"))
        #expect(readings.fanLabel == "1320 RPM")
    }

    @Test func sensorFailuresDoNotShowFalseTemperaturesOrHideStoppedFans() {
        let missing = HardwareSensorValue.readings(temperatures: ["Tp0T": -1, "Tp0E": .infinity], fans: [1: 0])
        #expect(missing.hottest == nil)
        #expect(missing.temperatureDetail == "— °C" && missing.temperatureLabel == "— °C")
        #expect(missing.fanLabel == "0 RPM")
    }

    @Test func decodesReadOnlySMCFormatsAndPreservesStoppedFans() {
        #expect(HardwareSensorValue.decode(type: "sp78", bytes: [0x30,0x80]) == 48.5)
        #expect(HardwareSensorValue.decode(type: "fpe2", bytes: [0x17,0x70]) == 1500)
        #expect(HardwareSensorValue.decode(type: "flt ", bytes: [0,0,0x48,0x42]) == 50)
        #expect(HardwareSensorValue.decode(type: "flt ", bytes: [0,0,0xC0,0x7F]) == nil)
        #expect(HardwareSensorValue.decode(type: "sp78", bytes: [0]) == nil)
        let data = HardwareSensorValue.readings(temperatures: ["working":53,"absent":0,"bad":999], fans:[0:0,1:1500,2:-1])
        #expect(data.temperatures == ["working":53] && data.fans == [0:0,1:1500])
    }
}
