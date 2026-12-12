import Foundation
import Security

public protocol SecretStore: Sendable {
    func secrets(for accountID: String) -> AccountSecrets?
    func save(_ secrets: AccountSecrets, for accountID: String) throws
    func delete(accountID: String)
}

/// Keychain storage, this device only, readable after the first unlock so a push can wake the app on a
/// locked phone and register. Never synchronized to iCloud.
public struct KeychainSecretStore: SecretStore {
    let service: String

    public init(service: String) { self.service = service }

    public func secrets(for accountID: String) -> AccountSecrets? {
        guard let sip = read("\(accountID).sip"), let token = read("\(accountID).token") else { return nil }
        return AccountSecrets(sipPassword: sip, accountToken: token)
    }

    public func save(_ secrets: AccountSecrets, for accountID: String) throws {
        try write(secrets.sipPassword, "\(accountID).sip")
        try write(secrets.accountToken, "\(accountID).token")
    }

    public func delete(accountID: String) {
        for key in ["\(accountID).sip", "\(accountID).token"] { SecItemDelete(query(key) as CFDictionary) }
    }

    public struct KeychainError: Error { public let status: OSStatus }

    private func query(_ key: String) -> [String: Any] {
        // iOS always uses the data protection keychain. On the Mac that keychain needs a provisioning
        // profile, so the Mac app uses the login keychain (items are private to the signed app).
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private func read(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func write(_ value: String, _ key: String) throws {
        SecItemDelete(query(key) as CFDictionary)
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        #if os(iOS)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        q[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

/// For tests and previews.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var items: [String: AccountSecrets] = [:]
    private let lock = NSLock()
    public init() {}
    public func secrets(for accountID: String) -> AccountSecrets? { lock.withLock { items[accountID] } }
    public func save(_ secrets: AccountSecrets, for accountID: String) throws { lock.withLock { items[accountID] = secrets } }
    public func delete(accountID: String) { lock.withLock { items[accountID] = nil } }
}
