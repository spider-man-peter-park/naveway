import Darwin
import Foundation

enum AppJunkRules {
    struct Result {
        var groups: [JunkCategory: [JunkFile]] = [:]
        var unreadable = 0
        var firstDeniedPath: URL?
        var truncated = false

        mutating func recordFailure(_ url: URL, _ error: Error) {
            unreadable += 1
            if firstDeniedPath == nil, SharedStorageReading.failureState(error as NSError) == .permissionDenied {
                firstDeniedPath = url
            }
        }
    }

    static func matchesVSIX(_ item: InventoryItem) throws -> Bool {
        let required = ["extension.vsixmanifest", "extension/package.json"]
        let names = try ArchiveDirectory.members(of: item, matching: required)
        return names.count == required.count && Set(names.map(String.init)) == Set(required)
    }

    static func scan(home: URL, now: Date = Date()) throws -> Result {
        let files = FileManager.default
        var result = Result()
        let limit = 600
        func children(_ root: URL) throws -> [URL] {
            try Task.checkCancellation()
            guard root.resolvingSymlinksInPath().standardizedFileURL.path == root.standardizedFileURL.path else { return [] }
            do { return try files.contentsOfDirectory(atPath: root.path).sorted().map { root.appendingPathComponent($0) } }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
            catch { result.recordFailure(root, error); return [] }
        }
        func boundedChildren(_ root: URL, maximum: Int) throws -> [URL] {
            try Task.checkCancellation()
            guard root.resolvingSymlinksInPath().standardizedFileURL.path == root.standardizedFileURL.path else { return [] }
            do {
                guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return [] }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return []
            } catch {
                result.recordFailure(root, error)
                return []
            }
            guard let enumerator = files.enumerator(at: root, includingPropertiesForKeys: [],
                                                    options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
                                                    errorHandler: { url, error in result.recordFailure(url, error); return false })
            else { result.unreadable += 1; return [] }
            var urls: [URL] = []
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                guard urls.count < maximum else { result.truncated = true; break }
                urls.append(root.appendingPathComponent(url.lastPathComponent))
            }
            return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        func include(_ url: URL, root: URL, group: JunkCategory, ageDays: Double,
                     blockedBundle: String? = nil, gradleDaemonPID: pid_t? = nil) throws {
            try Task.checkCancellation()
            guard (result.groups[group]?.count ?? 0) < limit else { result.truncated = true; return }
            do {
                guard let item = try InventoryItem(checking: url, directory: false, requiresSingleLink: true) else { return }
                let modified = Double(item.modifiedSeconds) + Double(item.modifiedNanoseconds) / 1e9
                guard modified < now.timeIntervalSince1970 - ageDays * 86400 else { return }
                if group == .codeExtensions {
                    guard try matchesVSIX(item) else { return }
                    try item.verify(in: root, directory: false, unchanged: true, requiresSingleLink: true)
                }
                result.groups[group, default: []].append(JunkFile(item: item, root: root, blockedBundle: blockedBundle,
                                                                  gradleDaemonPID: gradleDaemonPID, appRule: group))
            } catch is CancellationError {
                throw CancellationError()
            } catch { result.recordFailure(url, error) }
        }
        let prefix = home.appendingPathComponent("Library/Application Support")
        for (app, id) in [("Code","com.microsoft.VSCode"),("Code - Insiders","com.microsoft.VSCodeInsiders")] {
            let store = prefix.appendingPathComponent(app + "/CachedExtensionVSIXs")
            for url in try children(store) {
                let name = url.lastPathComponent
                guard name.range(of: #"\A[A-Za-z0-9_-]+\.[A-Za-z0-9_.-]+-[0-9]+\.[0-9]+\.[0-9]+([-.][A-Za-z0-9.-]+)?\z"#,
                                 options: .regularExpression) != nil else { continue }
                try include(url, root: store, group: .codeExtensions, ageDays: 7, blockedBundle: id)
            }
            let sessions = prefix.appendingPathComponent(app + "/logs")
            for session in try children(sessions) where session.lastPathComponent.range(of: #"^[0-9]{8}T[0-9]{6}$"#, options: .regularExpression) != nil {
                for url in try children(session) where url.pathExtension.lowercased() == "log" {
                    try include(url, root: session, group: .codeLogs, ageDays: 14, blockedBundle: id)
                }
            }

            let cachedData = prefix.appendingPathComponent(app + "/CachedData")
            var remainingCacheFiles = 4096
            for version in try boundedChildren(cachedData, maximum: 128) {
                let commit = version.lastPathComponent.utf8
                guard commit.count == 40, isHex(commit) else { continue }
                if remainingCacheFiles == 0 || (result.groups[.codeData]?.count ?? 0) >= limit {
                    result.truncated = true
                    break
                }
                let entries = try boundedChildren(version, maximum: remainingCacheFiles)
                remainingCacheFiles -= entries.count
                for url in entries {
                    try Task.checkCancellation()
                    guard url.lastPathComponent.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_.-]*-[0-9a-f]{32}\.code\z"#,
                                                      options: .regularExpression) != nil,
                          url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
                    else { continue }
                    try include(url, root: version, group: .codeData, ageDays: 14, blockedBundle: id)
                }
            }
        }

        let jetbrains = home.appendingPathComponent("Library/Logs/JetBrains")
        let products = ["IntelliJIdea","IdeaIC","GoLand","PhpStorm","WebStorm","PyCharm","PyCharmCE","Rider","DataGrip","CLion","RubyMine","RustRover","Aqua"]
        for folder in try children(jetbrains) {
            guard products.contains(where: { prefix in
                let name = folder.lastPathComponent
                return name.hasPrefix(prefix) && name.dropFirst(prefix.count).first?.isNumber == true
            }) else { continue }
            for url in try children(folder) {
                let name = url.lastPathComponent
                if name.range(of: #"^idea(\.log\.[0-9]+|\.[0-9]+\.log)(\.gz)?$"#, options: .regularExpression) != nil {
                    try include(url, root: folder, group: .jetBrainsLogs, ageDays: 7, blockedBundle: "com.jetbrains.")
                }
            }
        }

        let go = home.appendingPathComponent("Library/Caches/go-build")
        for folder in try children(go) {
            let bucket = folder.lastPathComponent
            guard bucket.utf8.count == 2 && isHex(bucket.utf8) else { continue }
            if (result.groups[.goBuild]?.count ?? 0) >= limit { result.truncated = true; break }
            for url in try children(folder) {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                guard name.utf8.count == 66, name.hasPrefix(bucket), name.hasSuffix("-a") || name.hasSuffix("-d"),
                      isHex(name.utf8.prefix(64)) else { continue }
                try include(url, root: folder, group: .goBuild, ageDays: 7)
            }
        }

        let daemonLogs = home.appendingPathComponent(".gradle/daemon")
        var remainingDaemonFiles = 4096
        for version in try boundedChildren(daemonLogs, maximum: 128) {
            guard version.lastPathComponent.range(of: #"\A[0-9]+(?:\.[0-9]+)+\z"#, options: .regularExpression) != nil
            else { continue }
            if remainingDaemonFiles == 0 || (result.groups[.gradleDaemonLogs]?.count ?? 0) >= limit {
                result.truncated = true
                break
            }
            let entries = try boundedChildren(version, maximum: remainingDaemonFiles)
            remainingDaemonFiles -= entries.count
            for url in entries {
                try Task.checkCancellation()
                guard let pid = GradleDaemonProcess.pid(in: url.lastPathComponent),
                      url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
                else { continue }
                try include(url, root: version, group: .gradleDaemonLogs, ageDays: 30, gradleDaemonPID: pid)
            }
        }
        return result
    }

    private static func isHex<C: Collection>(_ value: C) -> Bool where C.Element == UInt8 {
        value.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum GradleDaemonProcess {
    typealias Probe = @Sendable (pid_t) -> (status: Int32, error: Int32)

    static let systemProbe: Probe = { pid in
        let status = Darwin.kill(pid, 0)
        return (status, errno)
    }

    static func isAbsent(_ pid: pid_t, using probe: Probe) -> Bool {
        guard pid > 0 else { return false }
        let result = probe(pid)
        return result.status == -1 && result.error == ESRCH
    }

    static func pid(in filename: String) -> pid_t? {
        let prefix = "daemon-"
        let suffix = ".out.log"
        guard filename.hasPrefix(prefix), filename.hasSuffix(suffix) else { return nil }
        let digits = filename.dropFirst(prefix.count).dropLast(suffix.count)
        guard !digits.isEmpty, digits.first != "0", digits.utf8.allSatisfy({ (48...57).contains($0) })
        else { return nil }
        return pid_t(digits)
    }
}
