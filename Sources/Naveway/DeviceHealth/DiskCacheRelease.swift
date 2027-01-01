import Foundation

enum DiskCacheRelease {
    enum Failure: Error { case declined(Int32) }

    static func run(using execute: (Process) async throws -> Int32 = waitForExit) async throws {
        try Task.checkCancellation()
        let process = Process()
        // Fixed system binary, without a shell, user arguments or elevated privileges.
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/purge")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status = try await execute(process)
        guard status == 0 else { throw Failure.declined(status) }
    }

    private static func waitForExit(_ process: Process) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
            do {
                try Task.checkCancellation()
                try process.run()
            } catch { continuation.resume(throwing: error) }
        }
    }
}
