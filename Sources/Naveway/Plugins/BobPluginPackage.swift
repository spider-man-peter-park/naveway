import Foundation

enum BobPluginKind: String, Codable, CaseIterable {
    case translate, ocr, tts
}

struct BobPluginOption: Codable, Identifiable {
    struct Choice: Codable { let title: String; let value: String }
    struct TextConfig: Codable { let type: String? }
    let identifier: String
    let type: String
    let title: String
    let defaultValue: String?
    let menuValues: [Choice]?
    let textConfig: TextConfig?
    var id: String { identifier }
    var secret: Bool { type == "text" && textConfig?.type != "visible" }
}

struct BobPluginManifest: Codable {
    let identifier: String
    let name: String
    let version: String
    let category: BobPluginKind
    let options: [BobPluginOption]?
    let minBobVersion: String?
}

struct BobPluginPackage: Codable, Identifiable {
    var id: String { info.identifier }
    let info: BobPluginManifest
    let scripts: [String: String]
    var originalManifest: String?
}

struct BobService: Codable, Identifiable {
    var package: BobPluginPackage
    var enabled = false
    var options: [String: String] = [:]
    var hosts: [String] = []
    var id: String { package.id }
}

struct BobPluginFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum BobPluginArchive {
    private static let scriptLimit = 2 * 1024 * 1024

    static func read(_ url: URL) throws -> BobPluginPackage {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 16 * 1024 * 1024 else {
            throw BobPluginFailure("Choose a plugin package smaller than 16 MB.")
        }
        // Read one immutable copy. No archive entry is ever extracted to a filesystem path.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("package.zip")
        try FileManager.default.copyItem(at: url, to: archive)
        let listing = try member(["-Z1", archive.path], limit: 64 * 1024)
        guard let namesString = String(data: listing, encoding: .utf8) else { throw BobPluginFailure("Invalid ZIP directory.") }
        let names = namesString.split(separator: "\n").map(String.init)
        guard names.count <= 256, Set(names).count == names.count, names.contains("info.json"), names.contains("main.js") else {
            throw BobPluginFailure("The ZIP must contain info.json and main.js at its root, with unique member names.")
        }
        for name in names {
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !name.hasPrefix("/"), !name.contains("\\"), !components.contains(".."), !components.contains("."),
                  name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw BobPluginFailure("Unexpected member name in the plugin package.")
            }
        }
        let manifestData = try member(["-p", archive.path, "info.json"], limit: 96 * 1024)
        let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: manifestData)
        guard manifest.identifier.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)*$"#, options: .regularExpression) != nil,
              !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest.version.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)*$"#, options: .regularExpression) != nil else {
            throw BobPluginFailure("Invalid plugin identifier, name or version.")
        }
        if let minimum = manifest.minBobVersion, minimum.compare("1.21.3", options: .numeric) == .orderedDescending {
            throw BobPluginFailure("The plugin requires Bob API \(minimum). This host targets 1.21.3.")
        }
        let options = manifest.options ?? []
        guard Set(options.map(\.identifier)).count == options.count,
              options.allSatisfy({ !$0.identifier.isEmpty && ($0.type == "text" || ($0.type == "menu" && !($0.menuValues ?? []).isEmpty)) }) else {
            throw BobPluginFailure("Invalid or unsupported plugin options.")
        }
        var remaining = scriptLimit
        var scripts: [String: String] = [:]
        for name in names where name.hasSuffix(".js") {
            guard name.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_./@ -]*\.js$"#, options: .regularExpression) != nil else {
                throw BobPluginFailure("Unsupported script filename: \(name)")
            }
            let bytes = try member(["-p", archive.path, name], limit: remaining)
            guard let source = String(data: bytes, encoding: .utf8) else { throw BobPluginFailure("The script must use UTF-8.") }
            remaining -= bytes.count
            scripts[name] = source
        }
        return BobPluginPackage(info: manifest, scripts: scripts, originalManifest: String(data: manifestData, encoding: .utf8))
    }

    private static func member(_ arguments: [String], limit: Int) throws -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        defer {
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
        }
        var bytes = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 32_768), !chunk.isEmpty {
            guard chunk.count <= limit - bytes.count else { throw BobPluginFailure("The unpacked plugin exceeds the size limit.") }
            bytes.append(chunk)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw BobPluginFailure("The plugin ZIP could not be read.") }
        return bytes
    }
}

actor BobPluginStore {
    static let shared = BobPluginStore(file: URL.applicationSupportDirectory.appending(path: "Naveway/BobPlugins.json"))
    private let file: URL
    init(file: URL) { self.file = file }

    func list() throws -> [BobService] {
        do { return try JSONDecoder().decode([BobService].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    func install(_ package: BobPluginPackage) throws {
        var items = try list()
        if let index = items.firstIndex(where: { $0.id == package.id }) {
            let old = items[index]
            guard old.package.info.category == package.info.category,
                  package.info.version.compare(old.package.info.version, options: .numeric) == .orderedDescending else {
                throw BobPluginFailure("An update must retain the category and have a newer version.")
            }
            // Updating executable code requires the user to grant external access again.
            items[index] = BobService(package: package)
        } else { items.append(BobService(package: package)) }
        try save(items)
    }

    func configure(id: String, version: String, enabled: Bool, options: [String: String], hosts: [String]) throws {
        var items = try list()
        guard let i = items.firstIndex(where: { $0.id == id && $0.package.info.version == version }) else {
            throw BobPluginFailure("This plugin has changed. Reopen it to configure the current version.")
        }
        let persistable = Set((items[i].package.info.options ?? []).filter { !$0.secret }.map(\.identifier))
        let normalized = Set(hosts.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard normalized.allSatisfy({ $0.range(of: #"^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?$"#, options: .regularExpression) != nil }) else {
            throw BobPluginFailure("Enter exact HTTPS hostnames separated by commas.")
        }
        items[i].enabled = enabled
        items[i].options = options.filter { persistable.contains($0.key) }
        items[i].hosts = normalized.sorted()
        try save(items)
    }

    func remove(id: String) throws { try save(list().filter { $0.id != id }) }

    private func save(_ items: [BobService]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(items).write(to: file, options: .atomic)
    }
}
