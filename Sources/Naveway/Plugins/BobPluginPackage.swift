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
    var appcast: String? = nil
}

struct BobPluginPackage: Codable, Identifiable {
    var id: String { info.identifier }
    let info: BobPluginManifest
    let scripts: [String: String]
    var originalManifest: String?
    var resources: [String: Data]?
    var resourceDirectories: [String]?
}

struct BobService: Codable, Identifiable {
    var package: BobPluginPackage
    var enabled = false
    var options: [String: String] = [:]
    var hosts: [String] = []
    var updateHosts: [String]?
    var downloadHosts: Set<String> { Set(hosts + (updateHosts ?? [])) }
    var credentialsAccount: String?
    var installationID: UUID?
    var privateFiles: BobPrivateFiles?
    var id: String { package.id }
}

struct BobPluginFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum BobPluginArchive {
    private static let scriptLimit = 2 * 1024 * 1024

    static func validVersion(_ version: String) -> Bool {
        version.utf8.count <= 96 && version.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)*$"#, options:.regularExpression) != nil
    }

    static func supports(_ minimum: String) -> Bool {
        validVersion(minimum) && minimum.compare("1.21.3",options:.numeric) != .orderedDescending
    }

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
              validVersion(manifest.version) else {
            throw BobPluginFailure("Invalid plugin identifier, name or version.")
        }
        if let minimum = manifest.minBobVersion, !supports(minimum) {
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
        var resourceBytes = 2 * 1024 * 1024
        var resources: [String: Data] = [:]
        var directories: [String] = []
        for name in names where name != "info.json" && scripts[name] == nil && !name.hasPrefix("__MACOSX/") {
            let directory = name.hasSuffix("/")
            let path = directory ? String(name.dropLast()) : name
            // Info-ZIP interprets patterns even for a single member. Only literal member names may be read.
            guard BobPrivateFiles.valid(path), !path.hasPrefix("-"), !path.contains(where: { "*?[]".contains($0) }) else {
                throw BobPluginFailure("Unsupported package resource name.")
            }
            if directory { directories.append(path); continue }
            let data = try member(["-p", archive.path, path], limit: resourceBytes)
            resources[path] = data
            resourceBytes -= data.count
        }
        return BobPluginPackage(info: manifest, scripts: scripts, originalManifest: String(data: manifestData, encoding: .utf8),
                                resources: resources, resourceDirectories: directories)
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
    static let didChange = Notification.Name("NavewayBobServicesChanged")
    private let file: URL
    private let vault: any BobSecretVault
    private var session: [String: [String: String]] = [:]

    init(file: URL, vault: any BobSecretVault = BobKeychainVault()) {
        self.file = file
        self.vault = vault
    }

    func credentials(id: String, version: String) throws -> [String: String] {
        guard let service = try list().first(where: { $0.id == id && $0.package.info.version == version }) else {
            throw BobPluginFailure("The plugin changed. Reopen its settings.")
        }
        if let account = service.credentialsAccount { return try vault.load(account: account) }
        return session[id] ?? [:]
    }

    func runnable(id: String, kind: BobPluginKind, version: String? = nil) throws -> BobJob {
        guard let service = try list().first(where: { $0.id == id && $0.enabled && $0.package.info.category == kind }) else {
            throw BobPluginFailure("The selected plugin is disabled or was removed.")
        }
        if let version, version != service.package.info.version {
            throw BobPluginFailure("The selected plugin changed. Reload the available services.")
        }
        var job = BobJob(service: service, inspect: false)
        job.store = self
        if let account = service.credentialsAccount { job.sessionOptions = try vault.load(account: account) }
        else { job.sessionOptions = session[id] ?? [:] }
        return job
    }

    func list() throws -> [BobService] {
        do { return try JSONDecoder().decode([BobService].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    func installNew(_ package: BobPluginPackage) throws {
        guard try !list().contains(where:{ $0.id == package.id }) else { throw BobPluginFailure("This plugin is already installed. Reopen it to review the update.") }
        try install(package)
    }

    func install(_ package: BobPluginPackage) throws {
        let previous = try list()
        var items = previous
        var retiring: String?
        if let index = items.firstIndex(where: { $0.id == package.id }) {
            let old = items[index]
            guard old.package.info.category == package.info.category,
                  package.info.version.compare(old.package.info.version, options: .numeric) == .orderedDescending else {
                throw BobPluginFailure("An update must retain the category and have a newer version.")
            }
            // Updating executable code requires the user to grant external access again.
            retiring = old.credentialsAccount
            items[index] = BobService(package: package, installationID: UUID(), privateFiles: old.privateFiles)
        } else { items.append(BobService(package: package, installationID: UUID())) }
        try commit(items, previous: previous, retiring: retiring)
        session[package.id] = nil
    }

    func setUpdateHost(_ url:URL, allowed:Bool, for expected:BobService) throws {
        let valid = try BobPluginUpdates.validSource(url)
        guard let host = valid.host?.lowercased() else { throw BobPluginFailure("Invalid update hostname.") }
        var services = try list()
        guard let i = services.firstIndex(where: { $0.id == expected.id && $0.installationID == expected.installationID &&
            $0.package.info.version == expected.package.info.version }) else { throw BobPluginFailure("The plugin changed. Reopen its settings.") }
        var grants = Set(services[i].updateHosts ?? [])
        if allowed { grants.insert(host) } else { grants.remove(host) }
        services[i].updateHosts = grants.sorted()
        try save(services)
    }

    func apply(_ review:BobUpdateReview, confirmScopeChanges:Bool) throws {
        try Task.checkCancellation()
        let previous = try list()
        var items = previous
        guard let i = items.firstIndex(where:{ $0.id == review.installed.id }) else { throw BobPluginFailure("The plugin was removed.") }
        let old = items[i], next = review.package
        guard old.installationID == review.installed.installationID, old.package.info.version == review.installed.package.info.version,
              old.downloadHosts == review.installed.downloadHosts, old.hosts == review.installed.hosts,
              old.id == next.id, old.package.info.category == next.info.category,
              next.info.version.compare(old.package.info.version,options:.numeric) == .orderedDescending else {
            throw BobPluginFailure("The plugin or its grants changed. Check the update again.")
        }
        guard review.changes.isEmpty || confirmScopeChanges else { throw BobPluginFailure("Review and approve the private-option or update-source changes.") }
        let oldFields = Dictionary(uniqueKeysWithValues:(old.package.info.options ?? []).map { ($0.id,$0) })
        let fields = next.info.options ?? []
        let reusablePublic = fields.filter { !$0.secret && oldFields[$0.id]?.secret == false && oldFields[$0.id]?.type == $0.type }
        var updated = BobService(package:next,enabled:old.enabled,hosts:old.hosts,updateHosts:old.updateHosts,
                                 credentialsAccount:old.credentialsAccount,installationID:UUID(),privateFiles:old.privateFiles)
        for field in reusablePublic {
            if let value = old.options[field.id], field.type != "menu" || field.menuValues?.contains(where:{ $0.value == value }) == true {
                updated.options[field.id] = value
            }
        }
        let oldSecrets = Set((old.package.info.options ?? []).filter(\.secret).map(\.id))
        let preserved = Set(fields.filter { $0.secret && oldFields[$0.id]?.secret == true && oldFields[$0.id]?.title == $0.title }.map(\.id))
        if preserved == oldSecrets {
            items[i] = updated
            try commit(items,previous:previous,retiring:nil)
        } else {
            let values = try credentials(id:old.id,version:old.package.info.version).filter { preserved.contains($0.key) }
            let newAccount = old.credentialsAccount != nil && !values.isEmpty ? UUID().uuidString : nil
            if let newAccount { try vault.save(values,account:newAccount) }
            updated.credentialsAccount = newAccount
            items[i] = updated
            do { try commit(items,previous:previous,retiring:old.credentialsAccount) }
            catch { if let newAccount { try? vault.remove(account:newAccount) }; throw error }
            session[old.id] = newAccount == nil ? values : nil
        }
    }

    func validationJob(id:String,version:String) throws -> BobJob {
        guard let service = try list().first(where:{ $0.id == id && $0.package.info.version == version }) else {
            throw BobPluginFailure("The plugin changed. Reopen its settings.")
        }
        var job = BobJob(service:service,inspect:false)
        job.validate = true
        job.sessionOptions = try credentials(id:id,version:version)
        return job
    }

    func savePrivateFiles(_ files: BobPrivateFiles, for start: BobService) throws {
        try Task.checkCancellation()
        var items = try list()
        guard files.bounded, let index = items.firstIndex(where: { $0.id == start.id }),
              items[index].enabled, items[index].installationID == start.installationID,
              items[index].package.info.version == start.package.info.version,
              items[index].privateFiles?.revision == start.privateFiles?.revision else {
            throw BobPluginFailure("Plugin storage changed during this request. Run it again.")
        }
        var saved = files
        saved.revision = UUID()
        items[index].privateFiles = saved
        // File caches do not change the user's service selection or permissions.
        try save(items)
    }

    func configure(id: String, version: String, enabled: Bool, options: [String: String], hosts: [String],
                   rememberSecrets: Bool = false) throws {
        let previous = try list()
        var items = previous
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
        let privateFields = Set((items[i].package.info.options ?? []).filter(\.secret).map(\.id))
        let secrets = options.filter { privateFields.contains($0.key) && !$0.value.isEmpty }
        let oldAccount = items[i].credentialsAccount
        let account = rememberSecrets && !secrets.isEmpty ? UUID().uuidString : nil
        if let account { try vault.save(secrets, account: account) }
        items[i].credentialsAccount = account
        do {
            try commit(items, previous: previous, retiring: oldAccount)
        } catch {
            if let account { try vault.remove(account: account) }
            throw error
        }
        session[id] = account == nil ? secrets : nil
    }

    func remove(id: String) throws {
        let previous = try list()
        try commit(previous.filter { $0.id != id }, previous: previous, retiring: previous.first { $0.id == id }?.credentialsAccount)
        session[id] = nil
    }

    private func commit(_ items: [BobService], previous: [BobService], retiring account: String?) throws {
        try save(items)
        if let account {
            do { try vault.remove(account: account) }
            catch { try save(previous); throw error }
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func save(_ items: [BobService]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(items).write(to: file, options: .atomic)
    }
}
