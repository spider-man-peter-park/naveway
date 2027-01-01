import Foundation

enum BobPluginKind: String, Codable, CaseIterable, Sendable {
    case translate, ocr, tts, imageTranslate
}

struct BobPluginOption: Codable, Identifiable, Equatable, Sendable {
    struct Choice: Codable, Equatable, Sendable { let title: String; let value: String }
    struct TextConfig: Codable, Equatable, Sendable { let type: String? }
    struct ModelMenu: Codable, Equatable, Sendable {
        let models: [String]
        let values: [String]
    }
    let identifier: String
    let type: String
    let title: String
    let defaultValue: String?
    let menuValues: [Choice]?
    let textConfig: TextConfig?
    var navewayMenuByModel: [ModelMenu]? = nil
    var id: String { identifier }
    var secret: Bool { type == "text" && textConfig?.type != "visible" }

    var modelSelectionError: String {
        id == "reasoningEffort" ? "Choose a reasoning effort supported by this model." :
            "Choose a thinking mode supported by this model."
    }

    func menu(forModel model: String?) -> ModelMenu? {
        guard let menus = navewayMenuByModel, let model else { return nil }
        let raw = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = raw.hasPrefix("models/gemini-") ? String(raw.dropFirst("models/".count)) : raw
        let family = id.replacingOccurrences(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#, with: "", options: .regularExpression)
        return menus.first { $0.models.contains(id) } ?? menus.first { $0.models.contains(family) }
    }

    func choices(forModel model: String?) -> [Choice] {
        let choices = menuValues ?? []
        guard let menu = menu(forModel: model) else { return choices }
        return choices.filter { $0.value == defaultValue || menu.values.contains($0.value) }
    }

    func acceptsModelSelection(_ options: [String: String]) -> Bool {
        guard navewayMenuByModel != nil else { return true }
        let value = options[id] ?? defaultValue
        return choices(forModel: options["model"]).contains { $0.value == value }
    }
}

struct BobPluginManifest: Codable, Equatable, Sendable {
    let identifier: String
    let name: String
    let version: String
    let category: BobPluginKind
    let options: [BobPluginOption]?
    let minBobVersion: String?
    var appcast: String? = nil
    var navewayTranslationTargets: [String: [String]]? = nil
    var navewayGeneration: String? = nil

    var generation: BobModelGeneration? {
        guard supportsCustomPrompt, let navewayGeneration, let profile = BobModelGeneration(rawValue: navewayGeneration),
              profile.keys.allSatisfy({ key in
                  options?.contains { $0.id == key && $0.type == "text" && !$0.secret } == true
              }) else { return nil }
        return profile
    }

    var supportsCustomPrompt: Bool {
        guard category == .translate, let options,
              let mode = options.first(where: { $0.id == "promptMode" && $0.type == "menu" }),
              mode.defaultValue == "translation",
              mode.menuValues?.map(\.value) == ["translation", "custom"] else { return false }
        return ["rolePrompt", "userPrompt"].allSatisfy { key in
            options.contains { $0.id == key && $0.type == "text" && !$0.secret }
        }
    }

    var standardOptions: [BobPluginOption] {
        guard supportsCustomPrompt else { return options ?? [] }
        let custom = ["promptMode", "rolePrompt", "userPrompt"] + (generation?.keys ?? [])
        return (options ?? []).filter { !custom.contains($0.id) }
    }

    func modelSettingsError(_ settings: [String: String]) -> String? {
        if let invalid = options?.first(where: { !$0.acceptsModelSelection(settings) }) {
            return invalid.modelSelectionError
        }
        if supportsCustomPrompt, let error = BobTranslationPrompt.validationError(settings) { return error }
        return generation?.validationError(settings, manifest: self)
    }

    var knownModelIDs: [String] {
        let groups = (options ?? []).flatMap { $0.navewayMenuByModel ?? [] }
        var seen = Set<String>()
        return groups.flatMap(\.models).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

struct BobPluginPackage: Codable, Identifiable, Sendable {
    var id: String { info.identifier }
    let info: BobPluginManifest
    let scripts: [String: String]
    var originalManifest: String?
    var resources: [String: Data]?
    var resourceDirectories: [String]?
    var supportsOCRBounds: Bool?
    var imageTranslationTargets: [String]?

    func matchesRelease(_ other: Self) -> Bool {
        guard info == other.info, resources ?? [:] == other.resources ?? [:],
              Set(resourceDirectories ?? []) == Set(other.resourceDirectories ?? []),
              scripts.count == other.scripts.count else { return false }
        switch (originalManifest, other.originalManifest) {
        case (nil, nil): break
        case (let manifest?, let otherManifest?) where manifest.utf8.elementsEqual(otherManifest.utf8): break
        default: return false
        }
        return scripts.allSatisfy { name, source in
            other.scripts[name]?.utf8.elementsEqual(source.utf8) == true
        }
    }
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
    var recommendedHosts: [String]?
    var id: String { package.id }

    // Removing and reinstalling the same release creates a new installation.
    // Older stores can still have an installation without a UUID.
    struct Installation: Hashable, Sendable {
        let id: String
        let version: String
        let installationID: UUID?
    }

    var installation: Installation {
        Installation(id: id, version: package.info.version, installationID: installationID)
    }
}

struct BobPluginFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum BobPluginArchive {
    private static let scriptLimit = 2 * 1024 * 1024
    private static let resourceLimit = 2 * 1024 * 1024
    private static let manifestLimit = 96 * 1024

    static func validIdentifier(_ identifier: String) -> Bool {
        identifier.range(of: #"\A[a-z0-9]+(\.[a-z0-9]+)*\z"#, options: .regularExpression) != nil
    }

    static func validVersion(_ version: String) -> Bool {
        version.utf8.count <= 96 && version.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)*$"#, options:.regularExpression) != nil
    }

    static func supports(_ minimum: String) -> Bool {
        validVersion(minimum) && minimum.compare("1.21.3",options:.numeric) != .orderedDescending
    }

    private static func validate(_ manifest: BobPluginManifest) throws {
        guard validIdentifier(manifest.identifier),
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
    }

    private static func validScriptName(_ name: String) -> Bool {
        BobPrivateFiles.valid(name) && name.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_./@ -]*\.js\z"#, options: .regularExpression) != nil
    }

    private static func validResourceName(_ name: String) -> Bool {
        BobPrivateFiles.valid(name) && !name.hasPrefix("-") && !name.contains { "*?[]".contains($0) }
    }

    static func validateRestorable(_ package: BobPluginPackage) throws {
        try validate(package.info)
        let resources = package.resources ?? [:]
        let directories = package.resourceDirectories ?? []
        let names = Set(package.scripts.keys).union(resources.keys).union(directories)
        let fileCount = package.scripts.count + resources.count + directories.count
        guard package.scripts["main.js"] != nil, fileCount < 256, names.count == fileCount, !names.contains("info.json"),
              package.scripts.keys.allSatisfy(validScriptName),
              package.scripts.values.reduce(0, { $0 + $1.utf8.count }) <= scriptLimit,
              resources.keys.allSatisfy(validResourceName),
              directories.allSatisfy(validResourceName),
              resources.values.reduce(0, { $0 + $1.count }) <= resourceLimit else {
            throw SettingsBackupError.invalidContents
        }
        if let original = package.originalManifest {
            let data = Data(original.utf8)
            guard data.count <= manifestLimit,
                  (try? JSONDecoder().decode(BobPluginManifest.self, from: data)) == package.info else {
                throw SettingsBackupError.invalidContents
            }
        }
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
        let manifestData = try member(["-p", archive.path, "info.json"], limit: manifestLimit)
        let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: manifestData)
        try validate(manifest)
        var remaining = scriptLimit
        var scripts: [String: String] = [:]
        for name in names where name.hasSuffix(".js") {
            guard validScriptName(name) else {
                throw BobPluginFailure("Unsupported script filename: \(name)")
            }
            let bytes = try member(["-p", archive.path, name], limit: remaining)
            guard let source = String(data: bytes, encoding: .utf8) else { throw BobPluginFailure("The script must use UTF-8.") }
            remaining -= bytes.count
            scripts[name] = source
        }
        var resourceBytes = resourceLimit
        var resources: [String: Data] = [:]
        var directories: [String] = []
        for name in names where name != "info.json" && scripts[name] == nil && !name.hasPrefix("__MACOSX/") {
            let directory = name.hasSuffix("/")
            let path = directory ? String(name.dropLast()) : name
            // Info-ZIP interprets patterns even for a single member. Only literal member names may be read.
            guard validResourceName(path) else {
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
    private var session: [String: (installation: BobService.Installation, values: [String: String])] = [:]
    private var configurationRevision = UUID()
    private var ocrInspections: [BobService.Installation: Bool] = [:]

    init(file: URL, vault: any BobSecretVault = BobKeychainVault()) {
        self.file = file
        self.vault = vault
    }

    private func checkedList(id: String, expected: BobService.Installation?) throws -> [BobService] {
        let items = try list()
        if let expected, items.first(where: { $0.id == id })?.installation != expected {
            throw BobPluginFailure("The plugin changed. Reopen its settings.")
        }
        return items
    }

    func credentials(id: String, version: String, expected: BobService.Installation? = nil) throws -> [String: String] {
        guard let service = try checkedList(id: id, expected: expected).first(where: { $0.id == id && $0.package.info.version == version }) else {
            throw BobPluginFailure("The plugin changed. Reopen its settings.")
        }
        return try credentials(for: service)
    }

    private func sessionOptions(for service: BobService) -> [String: String] {
        guard let entry = session[service.id], entry.installation == service.installation else { return [:] }
        return entry.values
    }

    private func credentials(for service: BobService) throws -> [String: String] {
        // A queued request may have been cancelled while waiting for the store.
        try Task.checkCancellation()
        if let account = service.credentialsAccount { return try vault.load(account: account) }
        return sessionOptions(for: service)
    }

    func runnable(id: String, kind: BobPluginKind, version: String? = nil, expected: BobService.Installation? = nil) throws -> BobJob {
        let items = try checkedList(id: id, expected: expected)
        guard let service = items.first(where: { $0.id == id && $0.enabled && $0.package.info.category == kind }) else {
            throw BobPluginFailure("The selected plugin is disabled or was removed.")
        }
        if let version, version != service.package.info.version {
            throw BobPluginFailure("The selected plugin changed. Reload the available services.")
        }
        var job = BobJob(service: service, inspect: false)
        job.store = self
        job.sessionOptions = try credentials(for: service)
        return job
    }

    func list() throws -> [BobService] {
        do { return try JSONDecoder().decode([BobService].self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    func backupServices(includingCredentials: Bool) throws -> [NavewaySettingsBackup.Service] {
        try list().map { service in
            let fields = service.package.info.options ?? []
            let publicFields = Set(fields.filter { !$0.secret }.map(\.id))
            let privateFields = Set(fields.filter(\.secret).map(\.id))
            let credentials = includingCredentials ? try self.credentials(for: service) : [:]
            return NavewaySettingsBackup.Service(package: service.package,
                                                  options: service.options.filter { publicFields.contains($0.key) },
                                                  credentials: credentials.filter { privateFields.contains($0.key) && !$0.value.isEmpty },
                                                  hostnames: service.recommendedHosts ?? service.hosts)
        }
    }

    func reviewBackup(_ records: [NavewaySettingsBackup.Service]) throws -> SettingsServiceRestoreReview {
        try reviewBackup(records, against: list())
    }

    private func reviewBackup(_ records: [NavewaySettingsBackup.Service], against installed: [BobService]) throws -> SettingsServiceRestoreReview {
        guard Set(records.map(\.id)).count == records.count else { throw SettingsBackupError.invalidContents }
        let rows = try records.map { record in
            try record.validate()
            let action: SettingsServiceRestoreReview.Action
            let existing = installed.first { $0.id == record.id }
            if let existing {
                action = existing.package.matchesRelease(record.package) ? .restore : .keep
            } else { action = .install }
            return SettingsServiceRestoreReview.Row(id: record.id, name: record.package.info.name,
                                                   version: record.package.info.version, action: action,
                                                   installed: existing.map(SettingsServiceRestoreReview.InstalledConfiguration.init))
        }
        return SettingsServiceRestoreReview(rows: rows, revision: configurationRevision)
    }

    func restoreBackup(_ records: [NavewaySettingsBackup.Service], reviewed: SettingsServiceRestoreReview,
                       includingCredentials: Bool) throws {
        try Task.checkCancellation()
        guard !records.isEmpty else { return }
        try prepareDirectory()
        let destination = try CaptureExport.Destination(file)
        var items = try list()
        guard try reviewBackup(records, against: items) == reviewed else { throw SettingsBackupError.changed }
        guard reviewed.rows.contains(where: { $0.action != .keep }) else { return }
        var accounts: [String] = []
        do {
            for (record, row) in zip(records, reviewed.rows) where row.action != .keep {
                let existing = items.firstIndex { $0.id == record.id }
                var service = existing.map { items[$0] } ?? BobService(package: record.package, installationID: UUID())
                if existing == nil {
                    let hosts = try Self.normalizedHosts(record.hostnames ?? [])
                    service.recommendedHosts = hosts.isEmpty ? nil : hosts
                }
                service.options = record.options
                if includingCredentials, service.credentialsAccount == nil,
                   sessionOptions(for: service).isEmpty, !record.credentials.isEmpty {
                    let account = UUID().uuidString
                    do { try vault.save(record.credentials, account: account) }
                    catch { throw SettingsBackupError.credentialWriteFailed }
                    accounts.append(account)
                    service.credentialsAccount = account
                }
                if let existing { items[existing] = service }
                else { items.append(service) }
            }
            // Keychain access can wait for a user prompt. Recheck the store before publishing.
            let data = try JSONEncoder().encode(items)
            do { try destination.write { try $0.write(contentsOf: data) } }
            catch CaptureExport.Failure.destinationChanged { throw SettingsBackupError.changed }
            notifyChange()
        } catch {
            var failedRollback = false
            for account in accounts {
                do { try vault.remove(account: account) }
                catch { failedRollback = true }
            }
            if failedRollback { throw BobPluginFailure("Could not roll back the imported Keychain entries.") }
            throw error
        }
    }

    func markdownAssets(for source: BobMarkdownSource) throws -> BobMarkdownAssets? {
        guard let service = try list().first(where: {
            $0.package.info.category == .translate && BobMarkdownSource($0) == source
        }) else { return nil }
        return BobMarkdownAssets(source: source, packageFiles: service.package.resources ?? [:],
                                 privateFiles: service.privateFiles?.files ?? [:])
    }

    func positionedOCRServices(executable: URL?, only id: String? = nil) async throws -> [BobService] {
        var supported: [BobService] = []
        for var service in try list() where service.enabled && service.package.info.category == .ocr && (id == nil || service.id == id) {
            try Task.checkCancellation()
            let key = service.installation
            var capability = service.package.supportsOCRBounds ?? ocrInspections[key]
            if capability == nil {
                // Inspect only the package. Configured options, credentials and grants stay in the store.
                do {
                    capability = try await BobPluginRunner.inspected(service.package, executable: executable).supportsOCRBounds
                    if let capability {
                        if ocrInspections.count >= 64, let old = ocrInspections.keys.first { ocrInspections.removeValue(forKey: old) }
                        ocrInspections[key] = capability
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { continue }
            }
            if capability == true {
                service.package.supportsOCRBounds = true
                supported.append(service)
            }
        }
        return supported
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
        configurationRevision = UUID()
    }

    func apply(_ review:BobUpdateReview, confirmScopeChanges:Bool, correctedOptions: [String: String]? = nil) throws {
        try Task.checkCancellation()
        let previous = try list()
        var items = previous
        guard let i = items.firstIndex(where:{ $0.id == review.installed.id }) else { throw BobPluginFailure("The plugin was removed.") }
        let old = items[i], next = review.package
        guard old.installationID == review.installed.installationID, old.package.info.version == review.installed.package.info.version,
              old.downloadHosts == review.installed.downloadHosts, old.hosts == review.installed.hosts,
              old.options == review.installed.options,
              old.id == next.id, old.package.info.category == next.info.category,
              next.info.version.compare(old.package.info.version,options:.numeric) == .orderedDescending else {
            throw BobPluginFailure("The plugin or its grants changed. Check the update again.")
        }
        guard review.changes.isEmpty || confirmScopeChanges else { throw BobPluginFailure("Review and approve the private-option or update-source changes.") }
        let oldFields = Dictionary(uniqueKeysWithValues:(old.package.info.options ?? []).map { ($0.id,$0) })
        let fields = next.info.options ?? []
        var updated = BobService(package:next,enabled:old.enabled,hosts:old.hosts,updateHosts:old.updateHosts,
                                 credentialsAccount:old.credentialsAccount,installationID:UUID(),privateFiles:old.privateFiles)
        updated.options = try review.optionsForInstallation(corrected: correctedOptions)
        let oldSecrets = Set((old.package.info.options ?? []).filter(\.secret).map(\.id))
        let preserved = Set(fields.filter { $0.secret && oldFields[$0.id]?.secret == true && oldFields[$0.id]?.title == $0.title }.map(\.id))
        if preserved == oldSecrets {
            let values = sessionOptions(for: old)
            items[i] = updated
            try commit(items,previous:previous,retiring:nil)
            session[old.id] = values.isEmpty ? nil : (updated.installation, values)
        } else {
            let values = try credentials(id:old.id,version:old.package.info.version).filter { preserved.contains($0.key) }
            let newAccount = old.credentialsAccount != nil && !values.isEmpty ? UUID().uuidString : nil
            if let newAccount { try vault.save(values,account:newAccount) }
            updated.credentialsAccount = newAccount
            items[i] = updated
            do { try commit(items,previous:previous,retiring:old.credentialsAccount) }
            catch { if let newAccount { try? vault.remove(account:newAccount) }; throw error }
            session[old.id] = newAccount == nil && !values.isEmpty ? (updated.installation, values) : nil
        }
    }

    func validationJob(id: String, version: String, expected: BobService.Installation? = nil) throws -> BobJob {
        let items = try checkedList(id: id, expected: expected)
        guard let service = items.first(where: { $0.id == id && $0.package.info.version == version }) else {
            throw BobPluginFailure("The plugin changed. Reopen its settings.")
        }
        var job = BobJob(service:service,inspect:false)
        job.validate = true
        job.sessionOptions = try credentials(for: service)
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
                   rememberSecrets: Bool = false, expected: BobService.Installation? = nil) throws {
        let previous = try checkedList(id: id, expected: expected)
        var items = previous
        guard let i = items.firstIndex(where: { $0.id == id && $0.package.info.version == version }) else {
            throw BobPluginFailure("This plugin has changed. Reopen it to configure the current version.")
        }
        let persistable = Set((items[i].package.info.options ?? []).filter { !$0.secret }.map(\.identifier))
        let normalized = try Self.normalizedHosts(hosts)
        if BobLocalModelServer.allCases.contains(where: { $0.serviceID == id }),
           let local = BobLocalModelCatalog.bundled.server(for: items[i].package), local.port(in: options) == nil {
            throw BobPluginFailure("Enter a local server port from 1 to 65535.")
        }
        if let error = items[i].package.info.modelSettingsError(options) {
            throw BobPluginFailure(error)
        }
        items[i].enabled = enabled
        items[i].options = options.filter { persistable.contains($0.key) }
        items[i].hosts = normalized
        items[i].recommendedHosts = nil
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
        session[id] = account == nil && !secrets.isEmpty ? (items[i].installation, secrets) : nil
    }

    static func normalizedHosts(_ hosts: [String]) throws -> [String] {
        let normalized = Set(hosts.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard normalized.allSatisfy({ $0.range(of: #"^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?$"#, options: .regularExpression) != nil }) else {
            throw BobPluginFailure("Enter exact HTTPS hostnames separated by commas.")
        }
        return normalized.sorted()
    }

    func remove(id: String, expected: BobService.Installation? = nil) throws {
        let previous = try checkedList(id: id, expected: expected)
        try commit(previous.filter { $0.id != id }, previous: previous, retiring: previous.first { $0.id == id }?.credentialsAccount)
        session[id] = nil
    }

    private func commit(_ items: [BobService], previous: [BobService], retiring account: String?) throws {
        try save(items)
        if let account {
            do { try vault.remove(account: account) }
            catch { try save(previous); throw error }
        }
        notifyChange()
    }

    private func notifyChange() {
        configurationRevision = UUID()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
    }

    private func save(_ items: [BobService]) throws {
        try prepareDirectory()
        try JSONEncoder().encode(items).write(to: file, options: .atomic)
    }
}
