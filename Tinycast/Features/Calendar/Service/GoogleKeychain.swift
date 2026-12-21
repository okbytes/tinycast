import Foundation
import Security

/// Closure-backed secret storage so tests never touch the login Keychain.
struct GoogleSecretStorage: Sendable {
    let load: @Sendable (String) throws -> Data?
    let save: @Sendable (Data, String) throws -> Void
    let delete: @Sendable (String) throws -> Void

    /// Debug and Release builds carry different bundle identifiers, so their tokens never collide.
    static func keychain(
        service: String = "\(Bundle.main.bundleIdentifier ?? "com.tinycast.app").google.tasks"
    ) -> GoogleSecretStorage {
        GoogleSecretStorage(
            load: { account in
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                    kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                ]
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                switch status {
                case errSecSuccess:
                    return item as? Data
                case errSecItemNotFound:
                    return nil
                default:
                    throw GoogleKeychainError.unexpectedStatus(status)
                }
            },
            save: { data, account in
                let identity: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                    kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                ]
                var attributes = identity
                attributes[kSecValueData as String] = data
                attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                let added = SecItemAdd(attributes as CFDictionary, nil)
                guard added != errSecSuccess else { return }
                guard added == errSecDuplicateItem else {
                    throw GoogleKeychainError.unexpectedStatus(added)
                }
                let updates: [String: Any] = [
                    kSecValueData as String: data,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                ]
                let updated = SecItemUpdate(identity as CFDictionary, updates as CFDictionary)
                guard updated == errSecSuccess else {
                    throw GoogleKeychainError.unexpectedStatus(updated)
                }
            },
            delete: { account in
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: account,
                    kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                ]
                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw GoogleKeychainError.unexpectedStatus(status)
                }
            }
        )
    }
}

enum GoogleKeychainError: Error, Equatable, Sendable {
    case unexpectedStatus(OSStatus)
}
