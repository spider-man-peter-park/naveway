import Foundation

/// Both domains are virtual. A plugin string never becomes a path on the host filesystem.
struct BobPrivateFiles: Codable, Equatable {
    var revision: UUID?
    var files: [String: Data] = [:]
    var directories: Set<String> = []

    static let capacity = 1024 * 1024
    static let entryLimit = 128

    static func valid(_ path: String) -> Bool {
        !path.isEmpty && path.utf8.count <= 512 && !path.contains("\\") &&
        path.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } &&
        path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 128 }
    }

    var bounded: Bool {
        let names = Set(files.keys)
        guard files.count + directories.count <= Self.entryLimit,
              files.values.reduce(0, { $0 + $1.count }) <= Self.capacity,
              names.isDisjoint(with: directories) else { return false }
        return names.union(directories).allSatisfy { path in
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            return Self.valid(path) && (parent.isEmpty || directories.contains(parent))
        }
    }
}

final class BobVirtualFiles {
    private struct Domain {
        let writable: Bool
        let key: String
    }

    private var package: BobPrivateFiles
    private(set) var state: BobPrivateFiles
    private let inspection: Bool
    private(set) var changed = false

    init(job: BobJob) {
        var resources = job.service.package.resources ?? [:]
        for (key, script) in job.service.package.scripts { resources[key] = Data(script.utf8) }
        if let manifest = job.service.package.originalManifest { resources["info.json"] = Data(manifest.utf8) }
        var directories = Set(job.service.package.resourceDirectories ?? [])
        for key in resources.keys {
            var parts = key.split(separator: "/").dropLast()
            while !parts.isEmpty { directories.insert(parts.joined(separator: "/")); parts = parts.dropLast() }
        }
        package = BobPrivateFiles(files: resources, directories: directories)
        inspection = job.inspect
        state = job.inspect ? BobPrivateFiles() : job.service.privateFiles ?? BobPrivateFiles()
    }

    private func locate(_ path: String) -> Domain? {
        let cache = path == "$sandbox" || path.hasPrefix("$sandbox/")
        guard cache || path.hasPrefix("/") else { return nil }
        var key = String(path.dropFirst(cache ? min(9, path.count) : 1))
        if key.hasSuffix("/") { key.removeLast() }
        guard key.isEmpty || BobPrivateFiles.valid(key) else { return nil }
        return Domain(writable: cache, key: key)
    }

    func request(_ json: String) -> String {
        guard json.utf8.count <= 2 * BobPrivateFiles.capacity, let bytes = json.data(using: .utf8),
              let call = try? JSONSerialization.jsonObject(with: bytes) as? [String: String],
              let op = call["op"], let path = call["path"], let location = locate(path),
              !(inspection && location.writable) else { return "null" }
        let folder = location.writable ? state : package
        let key = location.key
        let isDirectory = key.isEmpty || folder.directories.contains(key)
        let file = folder.files[key]
        switch op {
        case "read": return encode(file?.base64EncodedString() as Any?)
        case "exists": return (isDirectory || file != nil) ? "true" : "false"
        case "isDirectory": return isDirectory ? "true" : "false"
        case "list":
            guard isDirectory else { return "null" }
            let prefix = key.isEmpty ? "" : key + "/"
            let all = Set(folder.files.keys).union(folder.directories)
            let children = Set(all.filter { $0.hasPrefix(prefix) && $0 != key }.compactMap { $0.dropFirst(prefix.count).split(separator: "/").first.map(String.init) })
            return encode(children.sorted())
        case "write", "mkdir", "delete":
            guard location.writable, !key.isEmpty else { return "false" }
            var next = state
            if op == "write" {
                guard !isDirectory, let value = call["data"], let data = Data(base64Encoded: value) else { return "false" }
                next.files[key] = data
            } else if op == "mkdir" {
                guard file == nil else { return "false" }
                var components: [Substring] = []
                for component in key.split(separator: "/") {
                    components.append(component)
                    next.directories.insert(components.joined(separator: "/"))
                }
            } else {
                guard file != nil || isDirectory else { return "false" }
                remove(key, from: &next)
            }
            return apply(next)
        case "copy", "move":
            guard !key.isEmpty, file != nil || isDirectory, op != "move" || location.writable,
                  let dst = call["dst"].flatMap(locate), dst.writable, !dst.key.isEmpty,
                  state.files[dst.key] == nil, !state.directories.contains(dst.key),
                  !(location.writable && dst.key.hasPrefix(key + "/")) else { return "false" }
            var next = state
            if op == "move" { remove(key, from: &next) }
            if let file { next.files[dst.key] = file }
            else {
                next.directories.insert(dst.key)
                for dir in folder.directories where dir.hasPrefix(key + "/") { next.directories.insert(dst.key + dir.dropFirst(key.count)) }
                for (name, data) in folder.files where name.hasPrefix(key + "/") { next.files[dst.key + name.dropFirst(key.count)] = data }
            }
            return apply(next)
        default: return "null"
        }
    }

    private func remove(_ key: String, from state: inout BobPrivateFiles) {
        state.files = state.files.filter { $0.key != key && !$0.key.hasPrefix(key + "/") }
        state.directories = state.directories.filter { $0 != key && !$0.hasPrefix(key + "/") }
    }

    private func apply(_ value: BobPrivateFiles) -> String {
        guard !inspection, value.bounded else { return "false" }
        if state != value { state = value; changed = true }
        return "true"
    }

    private func encode(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
