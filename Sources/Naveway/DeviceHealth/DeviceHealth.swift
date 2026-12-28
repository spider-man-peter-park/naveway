import AVFoundation
import Foundation
import IOKit
import IOKit.ps

struct CaptureDeviceActivity: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var kind: String
    var busyInAnotherApp: Bool
}

struct ActivityTransitions {
    private var previous: [String: Bool] = [:]

    mutating func accept(_ devices: [CaptureDeviceActivity]) -> [CaptureDeviceActivity] {
        let began = devices.filter { previous[$0.id] == false && $0.busyInAnotherApp }
        previous = devices.reduce(into: [:]) { $0[$1.id] = $1.busyInAnotherApp }
        return began
    }
}

struct PowerReading: Identifiable {
    var id: Int
    var name: String
    var percent: Int?
    var supply: String?
    var charging: Bool?
    var remainingMinutes: Int?
    var health: String?

    static func charge(current: Int?, maximum: Int?) -> Int? {
        guard let current, let maximum, maximum > 0, current >= 0, current <= maximum else { return nil }
        return Int((Double(current) / Double(maximum) * 100).rounded())
    }
}

enum DeviceHealthReader {
    // Discovery inspects device metadata. No capture session or audio engine is opened.
    static func devices() -> [CaptureDeviceActivity] {
        let groups: [(AVMediaType, [AVCaptureDevice.DeviceType], String)] = [
            (.video, [.builtInWideAngleCamera, .external, .continuityCamera], "Camera"),
            (.audio, [.microphone, .external], "Microphone")
        ]
        return groups.flatMap { media, types, kind in
            let session = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: media, position: .unspecified)
            return session.devices.map { device in
                CaptureDeviceActivity(id: kind + "." + device.uniqueID, name: device.localizedName,
                                      kind: kind, busyInAnotherApp: device.isInUseByAnotherApplication)
            }
        }.sorted { ($0.kind, $0.name, $0.id) < ($1.kind, $1.name, $1.id) }
    }

    static func power() -> [PowerReading] {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let values = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return [] }
        return values.enumerated().compactMap { index, item in
            guard let dict = IOPSGetPowerSourceDescription(snapshot, item)?.takeUnretainedValue() as? [String: Any]
            else { return nil }
            let isCharging = dict[kIOPSIsChargingKey] as? Bool
            let supply = dict[kIOPSPowerSourceStateKey] as? String
            let remaining: Int?
            if isCharging == true { remaining = dict[kIOPSTimeToFullChargeKey] as? Int }
            else if supply == kIOPSBatteryPowerValue { remaining = dict[kIOPSTimeToEmptyKey] as? Int }
            else { remaining = nil }
            return PowerReading(id: index, name: dict[kIOPSNameKey] as? String ?? "Power source",
                percent: PowerReading.charge(current: dict[kIOPSCurrentCapacityKey] as? Int,
                                             maximum: dict[kIOPSMaxCapacityKey] as? Int),
                supply: supply, charging: isCharging, remainingMinutes: remaining.flatMap { $0 > 0 ? $0 : nil },
                health: dict[kIOPSBatteryHealthKey] as? String)
        }
    }

    static func batteryCycles() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "CycleCount" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }

    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unavailable"
        }
    }
}
