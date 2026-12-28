import Foundation
import CoreFoundation

struct NetworkQualityReading {
    var downMbps: Double?
    var upMbps: Double?
    var idleLatency: Double?
    var rpm: Double?
    var downRPM: Double?
    var upRPM: Double?
    var issue: Failure?

    static func decode(_ data: Data, status: Int32 = 0) throws -> Self {
        var issue: Failure? = status == 0 ? nil : .exited(status)
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw issue ?? Failure.output
        }
        func number(_ key: String) -> NSNumber? {
            guard let value = dict[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return value
        }
        func nonnegative(_ key: String) -> Double? {
            guard let value = number(key)?.doubleValue, value.isFinite, value >= 0 else { return nil }
            return value
        }
        // In JSON mode the tool can return an error code with a successful process exit.
        if let code = number("error_code") as? Int, code != 0 { issue = .measurement(code) }
        let reading = Self(downMbps: nonnegative("dl_throughput").map { $0 / 1_000_000 },
                           upMbps: nonnegative("ul_throughput").map { $0 / 1_000_000 },
                           idleLatency: nonnegative("base_rtt"), rpm: nonnegative("responsiveness"),
                           downRPM: nonnegative("dl_responsiveness"), upRPM: nonnegative("ul_responsiveness"),
                           issue: issue)
        guard [reading.downMbps, reading.upMbps, reading.idleLatency, reading.rpm, reading.downRPM, reading.upRPM]
            .contains(where: { $0 != nil }) else { throw issue ?? Failure.output }
        return reading
    }

    enum Failure: Error, Equatable {
        case output, exited(Int32), measurement(Int)
    }
}

actor NetworkQualityRun {
    func run() async throws -> NetworkQualityReading {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        proc.arguments = ["-c"]
        return try await collect(proc)
    }

    func collect(_ proc: Process) async throws -> NetworkQualityReading {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("network-quality.json")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                proc.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
                do { try Task.checkCancellation(); try proc.run() }
                catch { continuation.resume(throwing: error) }
            }
        } onCancel: { Task { await self.cancel(proc) } }
        try Task.checkCancellation()
        return try NetworkQualityReading.decode(Data(contentsOf: file), status: status)
    }

    private func cancel(_ process: Process) {
        if process.isRunning { process.terminate() }
    }
}
