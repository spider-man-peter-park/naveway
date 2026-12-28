import AppKit
import Darwin
import Foundation

struct RunningMemoryApplication: Sendable {
    let pid: pid_t
    let name: String
    let bundlePath: String
    let executablePath: String
}

struct ProcessMemorySample: Sendable {
    let pid: pid_t
    let parentPID: pid_t
    let startedAt: UInt64
    let executablePath: String?
    let footprint: UInt64?
}

struct ApplicationMemoryUsage: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let footprint: UInt64?
    struct Member: Equatable, Identifiable, Sendable {
        let pid: pid_t
        let name: String?
        let footprint: UInt64?
        var id: pid_t { pid }
    }

    let processes: [Member]
    var processCount: Int { processes.count }
    let measuredProcesses: Int

    var partial: Bool { measuredProcesses < processCount }
}

struct ApplicationMemorySnapshot: Sendable {
    let sampledAt: Date
    let applications: [ApplicationMemoryUsage]

    func fresh(at now: Date = .now) -> Self? {
        (-1...15).contains(now.timeIntervalSince(sampledAt)) ? self : nil
    }
}

enum ApplicationMemoryReader {
    private struct Total {
        var bytes: UInt64 = 0
        var processes: [ApplicationMemoryUsage.Member] = []
        var measuredProcesses = 0

        mutating func add(_ process: ProcessMemorySample) {
            let name = process.executablePath?.split(separator: "/").last.map(String.init)
            let amount = process.footprint.flatMap { $0 <= UInt64.max - bytes ? $0 : nil }
            processes.append(.init(pid: process.pid, name: name, footprint: amount))
            if let amount {
                bytes += amount
                measuredProcesses += 1
            }
        }

        var ordered: [ApplicationMemoryUsage.Member] {
            processes.sorted {
                if $0.footprint == $1.footprint { return $0.pid < $1.pid }
                guard let left = $0.footprint else { return false }
                guard let right = $1.footprint else { return true }
                return left > right
            }
        }
    }

    @MainActor
    static func runningApplications() -> [RunningMemoryApplication] {
        NSWorkspace.shared.runningApplications.compactMap { application in
            guard !application.isTerminated, application.processIdentifier > 0,
                  let bundle = application.bundleURL,
                  bundle.pathExtension.lowercased() == "app",
                  let executable = application.executableURL else { return nil }
            return RunningMemoryApplication(pid: application.processIdentifier,
                                            name: application.localizedName ?? bundle.deletingPathExtension().lastPathComponent,
                                            bundlePath: bundle.path, executablePath: executable.path)
        }
    }

    static func read(applications: [RunningMemoryApplication]) -> ApplicationMemorySnapshot? {
        let user = geteuid()
        guard let identifiers = processIDs(user: user) else { return nil }
        let resolvedApps = applications.map { app in
            RunningMemoryApplication(pid: app.pid, name: app.name, bundlePath: canonicalPath(app.bundlePath),
                                     executablePath: canonicalPath(app.executablePath))
        }
        var processes: [ProcessMemorySample] = []
        for pid in identifiers where pid > 0 {
            guard !Task.isCancelled else { return nil }
            if let sample = readProcess(pid, user: user) { processes.append(sample) }
        }
        return ApplicationMemorySnapshot(sampledAt: .now, applications: rank(processes, applications: resolvedApps))
    }

    static func rank(_ processes: [ProcessMemorySample], applications: [RunningMemoryApplication]) -> [ApplicationMemoryUsage] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { $0.startedAt >= $1.startedAt ? $0 : $1 })
        let roots = applications.filter { byPID[$0.pid]?.executablePath == $0.executablePath }
        let bundlePaths = Set(roots.map(\.bundlePath)).sorted { $0.count < $1.count }
        let bundlePrefixes = bundlePaths.map { (path: $0, prefix: $0 + "/") }
        func containingBundle(_ path: String) -> String? {
            bundlePrefixes.first(where: { path.hasPrefix($0.prefix) })?.path
        }

        var owners: [pid_t: String] = [:]
        var appNames: [String: String] = [:]
        for root in roots {
            let owner = containingBundle(root.bundlePath + "/") ?? root.bundlePath
            owners[root.pid] = owner
            if root.bundlePath == owner { appNames[owner] = root.name }
        }

        // A helper inside a running app's bundle can be owned by launchd rather than by the app process.
        for process in byPID.values where owners[process.pid] == nil {
            if let path = process.executablePath { owners[process.pid] = containingBundle(path) }
        }

        var unresolved = Set<pid_t>()
        for process in byPID.values where owners[process.pid] == nil && !unresolved.contains(process.pid) {
            var trail: Set<pid_t> = []
            var current = process
            while owners[current.pid] == nil, !unresolved.contains(current.pid), trail.insert(current.pid).inserted,
                  let parent = byPID[current.parentPID], parent.startedAt <= current.startedAt {
                current = parent
            }
            if let owner = owners[current.pid] {
                for pid in trail { owners[pid] = owner }
            } else {
                unresolved.formUnion(trail)
            }
        }

        var totals: [String: Total] = [:]
        for (pid, owner) in owners {
            if let sample = byPID[pid] { totals[owner, default: Total()].add(sample) }
        }
        return totals.compactMap { path, total in
            guard let name = appNames[path] else { return nil }
            return ApplicationMemoryUsage(id: path, name: name, footprint: total.measuredProcesses > 0 ? total.bytes : nil,
                                          processes: total.ordered, measuredProcesses: total.measuredProcesses)
        }.sorted {
            if $0.footprint != $1.footprint {
                guard let left = $0.footprint else { return false }
                guard let right = $1.footprint else { return true }
                return left > right
            }
            let nameOrder = $0.name.localizedStandardCompare($1.name)
            return nameOrder == .orderedSame ? $0.id < $1.id : nameOrder == .orderedAscending
        }
    }

    private static func processIDs(user: uid_t) -> [pid_t]? {
        let type = UInt32(PROC_UID_ONLY)
        let estimate = proc_listpids(type, user, nil, 0)
        let stride = MemoryLayout<pid_t>.stride
        guard estimate > 0, Int(estimate) < 1_000_000 * stride else { return nil }
        for spare in [128, 512] {
            var pids = [pid_t](repeating: 0, count: Int(estimate) / stride + spare)
            let capacity = pids.count * stride
            let bytes = pids.withUnsafeMutableBytes { proc_listpids(type, user, $0.baseAddress, Int32($0.count)) }
            guard bytes > 0 else { return nil }
            if Int(bytes) < capacity { return Array(pids.prefix(Int(bytes) / stride)) }
        }
        return nil
    }

    private static func readProcess(_ pid: pid_t, user: uid_t) -> ProcessMemorySample? {
        guard let before = LocalProcessIdentity.read(pid, user: user) else { return nil }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        path[path.count - 1] = 0

        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        // The process may exit or its PID may be reassigned between the kernel calls.
        guard let after = LocalProcessIdentity.read(pid, user: user), after.startedAt == before.startedAt else { return nil }
        return ProcessMemorySample(pid: pid, parentPID: after.parent, startedAt: after.startedAt,
                                   executablePath: length > 0 ? canonicalPath(String(cString: path)) : nil,
                                   footprint: status == 0 ? usage.ri_phys_footprint : nil)
    }

    private static func canonicalPath(_ path: String) -> String {
        // Cocoa can omit the /private prefix for paths that the kernel returns in full.
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

enum LocalProcessIdentity {
    static func read(_ pid: pid_t, user: uid_t) -> (startedAt: UInt64, parent: pid_t)? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_uid == user, info.pbi_ppid <= UInt32(Int32.max),
              info.pbi_start_tvsec > 0, info.pbi_start_tvsec < UInt64.max / 1_000_000,
              info.pbi_start_tvusec < 1_000_000 else { return nil }
        return (info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec, pid_t(info.pbi_ppid))
    }
}
