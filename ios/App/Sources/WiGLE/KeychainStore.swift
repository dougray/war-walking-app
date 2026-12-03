import Foundation
import Security

/// Small generic-password Keychain wrapper. Items are this-device-only and
/// readable after first unlock (so a locked-phone run can still upload).
struct KeychainStore {
    let service: String

    static let wigle = KeychainStore(service: "com.warwalking.app.wigle")
    /// For the Strava pass (client id/secret, tokens).
    static let strava = KeychainStore(service: "com.warwalking.app.strava")

    func get(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func set(_ value: String?, for account: String) -> Bool {
        guard let value else { return delete(account) }
        let data = Data(value.utf8)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(base(account) as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = base(account)
            attrs.forEach { add[$0.key] = $0.value }
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    @discardableResult
    func delete(_ account: String) -> Bool {
        let s = SecItemDelete(base(account) as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }

    private func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// WiGLE API Name + Token (Android's WigleCredentialStore).
enum WigleCredentials {
    private static let store = KeychainStore.wigle

    static var apiName: String? { store.get("apiName") }
    static var apiToken: String? { store.get("apiToken") }
    /// Cached from the profile check, display only.
    static var username: String? { store.get("username") }

    static var hasCredentials: Bool {
        !(apiName ?? "").isEmpty && !(apiToken ?? "").isEmpty
    }

    static func save(apiName: String, apiToken: String, username: String?) {
        store.set(apiName, for: "apiName")
        store.set(apiToken, for: "apiToken")
        store.set(username, for: "username")
    }

    static func clear() {
        store.delete("apiName"); store.delete("apiToken"); store.delete("username")
    }
}
