import Darwin
import Foundation

struct RegisteredBackgroundItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let identifier: String
    let type: String
    let disposition: String
    let missingLocalTarget: Bool

    func displayType(using text: (String) -> String) -> String {
        let name = type.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)
        let key: String
        switch name.lowercased() {
        case "app": key = "Application"
        case "developer": key = "Developer"
        case "login item": key = "Login Item"
        case "legacy login item": key = "Legacy Login Item"
        case "agent": key = "Background Agent"
        case "legacy agent": key = "Legacy Background Agent"
        case "daemon": key = "Background Service"
        case "legacy daemon": key = "Legacy Background Service"
        case "background tasks": key = "Background Tasks"
        case "dock tile": key = "Dock Tile"
        default: return type
        }
        return text(key) + type.dropFirst(name.count)
    }

    func displayDisposition(using text: (String) -> String) -> String {
        guard disposition.first == "[", let end = disposition.firstIndex(of: "]") else { return disposition }
        let flags = disposition[disposition.index(after: disposition.startIndex)..<end].split(separator: ",")
        guard !flags.isEmpty else { return disposition }
        let labels = flags.map { flag in
            let value = flag.trimmingCharacters(in: .whitespaces)
            switch value.lowercased() {
            case "enabled": return text("Enabled")
            case "disabled": return text("Disabled")
            case "allowed": return text("Allowed")
            case "disallowed": return text("Disallowed")
            case "notified": return text("Notified")
            case "not notified": return text("Not Notified")
            case "visible": return text("Visible")
            case "hidden": return text("Hidden")
            default: return value
            }
        }
        return labels.joined(separator: " · ") + disposition[disposition.index(after: end)...]
    }
}

struct BackgroundRegistrationCatalog: Sendable {
    let items: [RegisteredBackgroundItem]
    let protectedLabels: Set<String>
    let policyPresent: Bool

    func routesToSettings(_ label: String) -> Bool {
        let label = label.lowercased()
        return policyPresent || label.hasPrefix("com.apple.") ||
            protectedLabels.contains(where: { $0 == label || $0.hasSuffix("." + label) })
    }

    enum Failure: LocalizedError {
        case unavailable, timedOut, unrecognized
        var errorDescription: String? {
            switch self {
            case .unavailable: "macOS background registrations are unavailable. Open Login Items in System Settings."
            case .timedOut: "macOS did not finish reading background registrations. Open Login Items in System Settings."
            case .unrecognized: "Naveway could not verify the registration format for this user. Open Login Items in System Settings."
            }
        }
    }

    // sfltool writes records for several UIDs. Parse each line in memory and
    // discard other users' names, paths and identifiers without retaining a dump.
    struct Parser {
        let uid: uid_t
        let allowedTargetRoots: [URL]
        private var section: Int?
        private var recognized = false
        private var policyPresent = false
        private var fields: [String:String] = [:]
        private var items: [RegisteredBackgroundItem] = []
        private var ids: Set<String> = []
        private var labels: Set<String> = []
        private var incomplete = false
        private var inEmbeddedList = false

        init(uid: uid_t, allowedTargetRoots: [URL] = []) {
            self.uid = uid
            self.allowedTargetRoots = allowedTargetRoots.map { $0.standardizedFileURL }
        }
        mutating func accept(_ line: String) {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = s.lowercased()
            if let prefix = ["records for uid", "items for uid"].first(where: { lower.hasPrefix($0) }) {
                finishItem()
                inEmbeddedList = false
                section = nil
                let suffix = s.dropFirst(prefix.count)
                let remainder = suffix.trimmingCharacters(in: CharacterSet(charactersIn: ": \t"))
                // Require the entire UID. A numeric prefix in an unknown header
                // must never make the following section look like this account.
                guard suffix.first == ":" || suffix.first?.isWhitespace == true,
                      let number = Int(remainder.prefix { $0 != ":" && !$0.isWhitespace }) else {
                    incomplete = true
                    return
                }
                section = number
                if section == Int(uid) { recognized = true }
                return
            }
            if section == nil || section == Int(uid) || section == -2,
               lower.filter({ !$0.isWhitespace }).contains("servicemanagement"), lower.contains("payload"), lower.contains("uuid") {
                let suffix = lower.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).last
                let value = suffix?.filter { !$0.isWhitespace }
                if !["0", "(none)", "[]", "()", "none"].contains(value ?? "") { policyPresent = true }
            }
            guard section == Int(uid) || section == -2 else { return }
            guard let colon = s.firstIndex(of: ":") else { return }
            let key = s[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "embedded item identifiers" {
                inEmbeddedList = true
                return
            }
            if key.first == "#", key.count > 1, key.dropFirst().allSatisfy({ $0.isNumber }) {
                if value.isEmpty {
                    finishItem()
                    inEmbeddedList = false
                } else if inEmbeddedList {
                    protect(value)
                }
                return
            }
            inEmbeddedList = false
            if key == "uuid" { finishItem() }
            // Global records supply only identifier collisions. No global names or paths reach the UI.
            guard section == Int(uid) || key == "identifier" || key == "uuid" else { return }
            if key == "identifier" {
                guard !value.isEmpty, value.utf8.count <= 512,
                      fields[key] == nil || fields[key] == value else {
                    incomplete = true
                    return
                }
            }
            if ["uuid","name","identifier","type","disposition","url","executable path"].contains(key), !value.isEmpty, value.utf8.count <= 512 {
                fields[key] = value
            }
        }

        private mutating func protect(_ identifier: String) {
            if labels.count >= 8_000 || identifier.utf8.count > 512 { incomplete = true; return }
            labels.insert(identifier.lowercased())
        }

        private mutating func finishItem() {
            defer { fields.removeAll(keepingCapacity: true) }
            guard let identifier = fields["identifier"] else { return }
            protect(identifier)
            guard section == Int(uid) else { return }
            let id = fields["uuid"] ?? identifier
            guard items.count < 2_000 else { incomplete = true; return }
            guard ids.insert(id).inserted else { return }
            let name = fields["name"].flatMap { $0 == "(null)" ? nil : $0 } ?? identifier
            items.append(.init(id: id, name: name, identifier: identifier,
                               type: fields["type"] ?? "—", disposition: fields["disposition"] ?? "—",
                               missingLocalTarget: hasMissingLocalTarget()))
        }

        private func hasMissingLocalTarget() -> Bool {
            ["url", "executable path"].contains { key in
                guard let value = fields[key] else { return false }
                let url: URL
                if value.hasPrefix("/") { url = URL(fileURLWithPath: value) }
                else if let file = URL(string: value), file.isFileURL,
                        file.host == nil || file.host == "" || file.host == "localhost",
                        file.query == nil, file.fragment == nil { url = file }
                else { return false }
                let path = url.standardizedFileURL
                guard path.path == url.path, allowedTargetRoots.contains(where: {
                    path.pathComponents.starts(with: $0.pathComponents) && path.pathComponents.count > $0.pathComponents.count
                }), path.resolvingSymlinksInPath().path == path.path else { return false }
                var info = Darwin.stat()
                guard lstat(path.path, &info) != 0 else { return false }
                return errno == ENOENT || errno == ENOTDIR
            }
        }

        mutating func finish() throws -> BackgroundRegistrationCatalog {
            finishItem()
            guard recognized, !incomplete else { throw Failure.unrecognized }
            return BackgroundRegistrationCatalog(items: items.sorted { ($0.name, $0.id) < ($1.name, $1.id) },
                                                 protectedLabels: labels, policyPresent: policyPresent)
        }
    }

    static func read() throws -> Self {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sfltool")
        process.arguments = ["dumpbtm"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.unavailable }
        defer {
            if process.isRunning {
                process.terminate()
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            try? pipe.fileHandleForReading.close()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 7
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let localRoots = [FileManager.default.homeDirectoryForCurrentUser, URL(fileURLWithPath: "/Applications"),
                          URL(fileURLWithPath: "/Library"), URL(fileURLWithPath: "/System/Applications"),
                          URL(fileURLWithPath: "/System/Library")]
        var parser = Parser(uid: getuid(), allowedTargetRoots: localRoots)
        var pending = Data(), buffer = [UInt8](repeating: 0, count: 8192), total = 0
        var eof = false
        while !eof || process.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timedOut }
            if eof { Thread.sleep(forTimeInterval: 0.02); continue }
            var fd = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
            let ready = Darwin.poll(&fd, 1, 150)
            if ready < 0 && errno != EINTR { throw Failure.unavailable }
            guard ready > 0 else { continue }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { eof = true; continue }
            if count < 0 { if errno == EINTR { continue }; throw Failure.unavailable }
            total += count
            guard total <= 16 * 1024 * 1024 else { throw Failure.unrecognized }
            pending.append(contentsOf: buffer.prefix(count))
            while let newline = pending.firstIndex(of: 10) {
                parser.accept(String(decoding: pending[..<newline], as: UTF8.self))
                pending.removeSubrange(...newline)
            }
            guard pending.count <= 65_536 else { throw Failure.unrecognized }
        }
        if !pending.isEmpty { parser.accept(String(decoding: pending, as: UTF8.self)) }
        guard process.terminationStatus == 0 else { throw Failure.unavailable }
        return try parser.finish()
    }
}
