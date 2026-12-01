import Foundation

enum DiskCacheRelease {
    static func run() async throws {
        let process = Process()
        // Fixed system binary, without a shell, user arguments or elevated privileges.
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/purge")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
              "macOS declined to clear the disk buffer cache (status \(status))."])
        }
    }
}
