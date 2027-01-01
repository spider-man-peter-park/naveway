import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

struct NavewaySettingsBackup: Codable, Sendable {
    struct Service: Codable, Sendable, Identifiable {
        let package: BobPluginPackage
        let options: [String: String]
        let credentials: [String: String]
        var hostnames: [String]? = nil
        var id: String { package.id }
    }

    let preferences: TranslationSettingsProfile
    let services: [Service]
    let deepLKeys: [String: String]

    func validate() throws {
        try preferences.validate()
        guard Set(services.map(\.id)).count == services.count,
              deepLKeys.allSatisfy({ entry in
                  guard let provider = TranslationProvider(rawValue: entry.key) else { return false }
                  return provider != .apple && !entry.value.isEmpty &&
                      entry.value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
              }) else { throw SettingsBackupError.invalidContents }
        for service in services { try service.validate() }
    }
}

struct SettingsServiceRestoreReview: Equatable, Sendable {
    enum Action: String, Sendable {
        case install = "Install as Disabled"
        case restore = "Restore Options"
        case keep = "Keep Installed Version"
    }

    // A second app instance does not share the store actor's in-memory revision.
    struct InstalledConfiguration: Equatable, Sendable {
        let installationID: UUID?
        let enabled: Bool
        let options: [String: String]
        let hosts: [String]
        let credentialsAccount: String?

        init(_ service: BobService) {
            installationID = service.installationID
            enabled = service.enabled
            options = service.options
            hosts = service.hosts
            credentialsAccount = service.credentialsAccount
        }
    }

    struct Row: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let version: String
        let action: Action
        let installed: InstalledConfiguration?
    }

    let rows: [Row]
    let revision: UUID
}

extension NavewaySettingsBackup.Service {
    func validate() throws {
        try BobPluginArchive.validateRestorable(package)
        _ = try BobPluginStore.normalizedHosts(hostnames ?? [])
        let fields = package.info.options ?? []
        let publicFields = fields.filter { !$0.secret }
        let privateFields = Set(fields.filter(\.secret).map(\.id))
        guard options.keys.allSatisfy(Set(publicFields.map(\.id)).contains),
              credentials.keys.allSatisfy(privateFields.contains),
              credentials.values.allSatisfy({ !$0.isEmpty }),
              package.info.modelSettingsError(options) == nil else {
            throw SettingsBackupError.invalidContents
        }
        if let server = BobLocalModelCatalog.bundled.server(for: package), server.port(in: options) == nil {
            throw SettingsBackupError.invalidContents
        }
    }
}

enum SettingsBackupError: LocalizedError {
    case invalidFile, invalidContents, couldNotUnlock, couldNotEncrypt, passphraseTooShort, tooLarge, changed
    case credentialWriteFailed, selectionChanged

    var errorDescription: String? {
        switch self {
        case .selectionChanged: "The selected backup changed. Choose the file again."
        case .invalidFile: "Choose a supported Naveway settings backup."
        case .invalidContents: "This backup contains unsupported settings or services."
        case .couldNotUnlock: "The passphrase is incorrect or the backup is damaged."
        case .couldNotEncrypt: "Could not encrypt the settings backup."
        case .passphraseTooShort: "Use a backup passphrase of at least 12 characters."
        case .tooLarge: "The settings backup exceeds the 128 MB limit."
        case .changed: "Installed services changed. Review the backup again."
        case .credentialWriteFailed: "Could not save service credentials to Keychain. Turn off Restore service credentials and try again."
        }
    }
}

enum SettingsBackupFile {
    static let fileExtension = "navewaybackup"
    private static let magic = Data("NavewaySettings\0\u{01}".utf8)
    private static let saltSize = 16
    private static let maximumSize = 128 * 1024 * 1024
    private static let rounds: UInt32 = 600_000

    static func seal(_ backup: NavewaySettingsBackup, passphrase: String) throws -> Data {
        guard passphrase.count >= 12 else { throw SettingsBackupError.passphraseTooShort }
        try backup.validate()
        let payload = try JSONEncoder().encode(backup)
        guard payload.count <= maximumSize - magic.count - saltSize - 28 else { throw SettingsBackupError.tooLarge }
        let salt = try randomSalt()
        let header = magic + salt
        let key = try key(for: passphrase, salt: salt)
        guard let combined = try AES.GCM.seal(payload, using: key, authenticating: header).combined else {
            throw SettingsBackupError.couldNotEncrypt
        }
        return header + combined
    }

    // The picker closes before the user types a passphrase. Keep the approved revision through decryption.
    struct Selection: Sendable {
        private let file: InventoryItem
        private let mode: mode_t
        private let owner: uid_t
        private let group: gid_t
        private let links: nlink_t
        private let flags: UInt32
        var url: URL { file.url }

        init(_ url: URL) throws {
            guard url.isFileURL, !url.path.utf8.contains(0),
                  let info = try InventoryItem.attributes(at: url),
                  let file = InventoryItem(url: url, directory: false, info: info) else {
                throw SettingsBackupError.invalidFile
            }
            guard file.bytes <= maximumSize else { throw SettingsBackupError.tooLarge }
            self.file = file
            mode = info.st_mode
            owner = info.st_uid
            group = info.st_gid
            links = info.st_nlink
            flags = info.st_flags
        }

        private func validate(_ handle: FileHandle) throws {
            var info = stat()
            // macOS can set UF_TRACKED or update extended attributes while the passphrase sheet is open.
            // Compare the content generation at both ends. Filesystems without it retain ctime.
            guard fstat(handle.fileDescriptor, &info) == 0, matches(info),
                  file.writeVersion == FileWriteVersion(descriptor: handle.fileDescriptor, info: info),
                  let current = try InventoryItem.attributes(at: url), matches(current),
                  file.writeVersion == FileWriteVersion(url.path, info: current) else {
                throw SettingsBackupError.selectionChanged
            }
        }

        private func matches(_ info: stat) -> Bool {
            file.matchesVersion(of: info) && info.st_mode == mode && info.st_uid == owner &&
                info.st_gid == group && info.st_nlink == links &&
                (info.st_flags ^ flags) & ~UInt32(UF_TRACKED) == 0
        }

        func read(passphrase: String) throws -> NavewaySettingsBackup {
            let handle: FileHandle
            do { handle = try file.openForReading() }
            catch let error as CocoaError where error.code == .fileReadNoPermission { throw error }
            catch { throw SettingsBackupError.selectionChanged }
            defer { try? handle.close() }
            try validate(handle)
            let bytes = try handle.read(upToCount: Int(file.bytes) + 1) ?? Data()
            try validate(handle)
            guard bytes.count == file.bytes else { throw SettingsBackupError.selectionChanged }
            let backup = try open(bytes, passphrase: passphrase)
            try validate(handle)
            return backup
        }
    }

    static func save(_ backup: NavewaySettingsBackup, passphrase: String,
                     to destination: CaptureExport.Destination) async throws {
        try Task.checkCancellation()
        let data = try seal(backup, passphrase: passphrase)
        try await destination.writeCancellable { try $0.write(contentsOf: data) }
    }

    static func open(_ bytes: Data, passphrase: String) throws -> NavewaySettingsBackup {
        let headerSize = magic.count + saltSize
        guard bytes.count <= maximumSize else { throw SettingsBackupError.tooLarge }
        guard bytes.count >= headerSize + 28, bytes.starts(with: magic) else { throw SettingsBackupError.invalidFile }
        let header = bytes.prefix(headerSize)
        let payload: Data
        do {
            let key = try key(for: passphrase, salt: Data(header.suffix(saltSize)))
            let box = try AES.GCM.SealedBox(combined: bytes.dropFirst(headerSize))
            payload = try AES.GCM.open(box, using: key, authenticating: header)
        } catch { throw SettingsBackupError.couldNotUnlock }
        guard let backup = try? JSONDecoder().decode(NavewaySettingsBackup.self, from: payload) else {
            throw SettingsBackupError.invalidContents
        }
        try backup.validate()
        return backup
    }

    private static func randomSalt() throws -> Data {
        var bytes = Data(count: saltSize)
        let status = bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, saltSize, address)
        }
        guard status == errSecSuccess else { throw SettingsBackupError.couldNotEncrypt }
        return bytes
    }

    private static func key(for passphrase: String, salt: Data) throws -> SymmetricKey {
        let password = Array(passphrase.utf8CString)
        let length = 32
        var derived = Data(count: length)
        let status = derived.withUnsafeMutableBytes { keyBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count - 1,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                                     keyBytes.bindMemory(to: UInt8.self).baseAddress, length)
            }
        }
        guard status == kCCSuccess else { throw SettingsBackupError.couldNotEncrypt }
        return SymmetricKey(data: derived)
    }
}
