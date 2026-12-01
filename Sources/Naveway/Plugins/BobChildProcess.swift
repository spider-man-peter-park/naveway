import Darwin
import Foundation

/// The spawning parent owns this PID until waitpid reaps it. Foundation never observes this child.
struct BobChildProcess: Sendable {
    let pid: pid_t

    static func launch(executable: URL, input: Int32, output: Int32, progressDirectory: URL? = nil, reportsProgress: Bool = true) throws -> Self {
        func check(_ code: Int32) throws {
            if code != 0 { throw POSIXError(.init(rawValue: code) ?? .EIO) }
        }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO))
        try check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        if let progressDirectory { try check(posix_spawn_file_actions_addchdir_np(&actions, progressDirectory.path)) }
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
        var pid: pid_t = 0
        try executable.path.withCString { path in
            try "--bob-plugin-worker".withCString { flag in
                let progress = progressDirectory == nil ? nil : strdup(reportsProgress ? "--stream-progress" : "--job-lifecycle")
                defer { free(progress) }
                var arguments: [UnsafeMutablePointer<CChar>?] = [UnsafeMutablePointer(mutating: path), UnsafeMutablePointer(mutating: flag), progress, nil]
                var environment: [UnsafeMutablePointer<CChar>?] = [nil]
                try check(posix_spawn(&pid, path, &actions, &attributes, &arguments, &environment))
            }
        }
        return Self(pid: pid)
    }

    private enum Status { case running, exited(Int32), unavailable(Int32) }

    private func status() -> Status {
        while true {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { return .exited(status) }
            if result == 0 { return .running }
            let code = errno
            if code != EINTR { return .unavailable(code) }
        }
    }

    func wait(timeout: TimeInterval, declaredTimeout: (() -> TimeInterval?)? = nil, onStop: (() -> Void)? = nil, poll: (() async -> Void)? = nil) async throws -> Int32 {
        let clock = ContinuousClock()
        let start = clock.now
        var deadline = start + .seconds(timeout)
        var awaitingDeclaration = declaredTimeout != nil
        do {
            while true {
                try Task.checkCancellation()
                if awaitingDeclaration, let value = declaredTimeout?(), value.isFinite, (30...300).contains(value) {
                    deadline = start + .seconds(value)
                    awaitingDeclaration = false
                }
                if let poll { await poll() }
                switch status() {
                case .exited(let status):
                    if let poll { await poll() }
                    return status
                case .unavailable(let code): throw POSIXError(.init(rawValue: code) ?? .ECHILD)
                case .running: break
                }
                guard clock.now < deadline else { throw BobPluginFailure("Plugin timed out.") }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch {
            if let onStop {
                onStop()
                // Give cooperative plugins a bounded chance to receive query.cancelSignal.
                let ended = await Task.detached {
                    for _ in 0..<12 {
                        if case .running = status() { try? await Task.sleep(for: .milliseconds(10)) }
                        else { return true }
                    }
                    return false
                }.value
                if ended { throw error }
            }
            await terminateAndReap()
            throw error
        }
    }

    private func terminateAndReap() async {
        // Recheck ownership before signaling. A child that exited early may already be reaped.
        guard case .running = status() else { return }
        _ = kill(pid, SIGKILL)
        // A cancelled caller must not interrupt cleanup, nor block the cooperative thread pool.
        let cleanup = Task.detached(priority: .utility) {
            for _ in 0..<50 {
                guard case .running = status() else { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            // If the kernel delays signal delivery, detach the sole remaining reaper.
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            }
        }
        await cleanup.value
    }
}
