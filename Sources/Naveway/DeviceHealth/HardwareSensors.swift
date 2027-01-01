import Darwin
import Foundation
import NavewaySensors

struct HardwareReadings {
    var temperatures: [String: Double] = [:]
    var fans: [Int: Double] = [:]

    var hottest: (key: String, value: Double)? {
        temperatures.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }
    }
}

enum CPUTemperatureKeys {
    static let current = keys(for: processorName())

    private static func processorName() -> String {
        var size = 128
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func keys(for processor: String) -> [String] {
        // AppleSMC uses case-sensitive probe identifiers. Several probes can belong to one core.
        // Hardware references: github.com/dkorunic/iSMC/blob/master/src/temp.txt and
        // github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md.
        func bank(_ prefix: String, _ suffixes: String) -> [String] {
            suffixes.map { prefix + String($0) }
        }
        let parts = processor.split(separator: " ")
        guard parts.first == "Apple", parts.count >= 2 else { return legacy }
        switch parts[1] {
        case "M1":
            let probes = "01245689ACDEGHIKLMOPQSTUWXYabc"
            return bank("Tp0", probes) + (parts.last == "Ultra" ? bank("Tp2", probes) : [])
        case "M2":
            return bank("Tp0", "01245689ACDEWXYabcefgijkmnoqrs") +
                bank("Tp1", "678ABCEFGIJKMNOghiklmopqstu") + bank("Te0", "456")
        case "M3":
            return bank("Tp0", "01245689ACDEGHIKLMOPQSTUVWXYabcefghijkmnoqrsuvwyz") +
                bank("Tp1", "0678EFGIJKQRS") + bank("Te0", "456GHIKLMPQRST")
        case "M4":
            return bank("Tp0", "01245689ACDEGHIKLMOPQSTUVWXYZabcdefgik") + bank("Te0", "45689AGHIRST")
        case "M5":
            return bank("Tp0", "048CGKORUXadgjmpuy")
        default:
            return legacy
        }
    }

    private static let legacy = ["TC0P", "TC0D", "TC0E"] + (0...16).map { String(format: "Tp%02d", $0) }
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
        guard !Task.isCancelled, SMCOpen() == 0 else { return HardwareReadings() }
        defer { _ = SMCClose() }
        var temperatures: [String: Double] = [:], fans: [Int: Double] = [:]
        for key in CPUTemperatureKeys.current {
            guard !Task.isCancelled else { return HardwareReadings() }
            if let value = readKey(key) { temperatures[key] = value }
        }
        for index in 0...9 {
            guard !Task.isCancelled else { return HardwareReadings() }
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
