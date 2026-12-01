import Foundation

struct NetworkQualityReading {
    var downMbps: Double?
    var upMbps: Double?
    var idleLatency: Double?
    var downRPM: Double?
    var upRPM: Double?

    static func decode(_ data: Data) throws -> Self {
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.output }
        func nonnegative(_ key: String) -> Double? {
            guard let value = dict[key] as? Double, value.isFinite, value >= 0 else { return nil }
            return value
        }
        let reading = Self(downMbps: nonnegative("dl_throughput").map { $0 / 1_000_000 },
                           upMbps: nonnegative("ul_throughput").map { $0 / 1_000_000 },
                           idleLatency: nonnegative("base_rtt"),
                           downRPM: nonnegative("dl_responsiveness"), upRPM: nonnegative("ul_responsiveness"))
        guard reading.downMbps != nil || reading.upMbps != nil || reading.idleLatency != nil else { throw Failure.output }
        return reading
    }

    enum Failure: LocalizedError {
        case output, exited(Int32)
        var errorDescription: String? {
            switch self {
            case .output: return "macOS returned no usable network quality measurements."
            case .exited(let code): return "The network quality test ended with status \(code)."
            }
        }
    }
}

actor NetworkQualityRun {
    private var process: Process?

    func run() async throws -> NetworkQualityReading {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("network-quality.json")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        proc.arguments = ["-c"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice
        process = proc
        defer { process = nil }
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                proc.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
                do { try Task.checkCancellation(); try proc.run() }
                catch { continuation.resume(throwing: error) }
            }
        } onCancel: { Task { await self.cancel() } }
        try Task.checkCancellation()
        guard status == 0 else { throw NetworkQualityReading.Failure.exited(status) }
        return try NetworkQualityReading.decode(Data(contentsOf: file))
    }

    func cancel() {
        if let process, process.isRunning { process.terminate() }
    }
}
