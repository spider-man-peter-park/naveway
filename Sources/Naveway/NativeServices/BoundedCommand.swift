import Darwin
import Foundation

enum BoundedCommand {
    enum Failure: Error, Equatable {
        case readFailed, timedOut, outputLimit, unsuccessful(Int32)
    }

    static func read(executable: URL, arguments: [String], environment: [String: String] = [:],
                     limit: Int, timeout: TimeInterval) throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = pipe
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try? pipe.fileHandleForWriting.close()
        defer {
            if process.isRunning {
                process.terminate()
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            try? pipe.fileHandleForReading.close()
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        var eof = false
        while !eof || process.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timedOut }
            if eof { Thread.sleep(forTimeInterval: 0.02); continue }
            var fd = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
            let ready = Darwin.poll(&fd, 1, 100)
            if ready < 0 && errno != EINTR { throw Failure.readFailed }
            guard ready > 0 else { continue }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { eof = true; continue }
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.readFailed
            }
            guard count <= limit - data.count else { throw Failure.outputLimit }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Failure.unsuccessful(process.terminationStatus)
        }
        return data
    }
}
