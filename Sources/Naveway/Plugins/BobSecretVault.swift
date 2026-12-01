import Foundation
import Security

protocol BobSecretVault: Sendable {
    func load(account: String) throws -> [String: String]
    func save(_ secrets: [String: String], account: String) throws
    func remove(account: String) throws
}

struct BobKeychainVault: BobSecretVault {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Naveway") + ".bob-plugin",
         kSecAttrAccount as String: account]
    }

    private func error(_ status: OSStatus) -> BobPluginFailure {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
        return BobPluginFailure("Keychain: " + reason)
    }

    func load(account: String) throws -> [String: String] {
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        var output: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &output)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let data = output as? Data else { throw error(status) }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    func save(_ secrets: [String: String], account: String) throws {
        var item = query(account)
        item[kSecValueData as String] = try JSONEncoder().encode(secrets)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw error(status) }
    }

    func remove(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }
}
