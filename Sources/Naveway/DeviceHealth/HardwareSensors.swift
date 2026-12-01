import Foundation
import NavewaySensors

struct HardwareReadings {
    var temperatures: [String: Double] = [:]
    var fans: [Int: Double] = [:]
}

enum HardwareSensorValue {
    static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch (type, bytes.count) {
        case ("sp78", 2):
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case ("fpe2", 2):
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case ("flt ", 4):
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Float(bitPattern: bits)
            return value.isFinite ? Double(value) : nil
        default: return nil
        }
    }

    static func readings(temperatures: [String: Double], fans: [Int: Double]) -> HardwareReadings {
        HardwareReadings(temperatures: temperatures.filter { $0.value.isFinite && $0.value > 0 && $0.value <= 140 },
                         fans: fans.filter { $0.value.isFinite && (0...30_000).contains($0.value) })
    }
}

actor HardwareSensors {
    static let shared = HardwareSensors()

    func read() -> HardwareReadings {
        guard SMCOpen() == 0 else { return HardwareReadings() }
        defer { _ = SMCClose() }
        var temperatures: [String: Double] = [:], fans: [Int: Double] = [:]
        let temperatureKeys = ["TC0P", "TC0D", "TC0E"] + (0...16).map { String(format: "Tp%02d", $0) }
        for key in temperatureKeys {
            if let value = readKey(key) { temperatures[key] = value }
        }
        for index in 0...9 {
            if let value = readKey("F\(index)Ac") { fans[index] = value }
        }
        return HardwareSensorValue.readings(temperatures: temperatures, fans: fans)
    }

    private func readKey(_ key: String) -> Double? {
        var kind = [CChar](repeating: 0, count: 4), bytes = [UInt8](repeating: 0, count: 32), size: UInt32 = 0
        guard SMCRead(key, &kind, &size, &bytes) == 0, size <= 32 else { return nil }
        return HardwareSensorValue.decode(type: String(decoding: kind.map { UInt8(bitPattern: $0) }, as: UTF8.self),
                                          bytes: Array(bytes.prefix(Int(size))))
    }
}
