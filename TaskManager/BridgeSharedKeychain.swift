import Foundation
import Security
import CryptoKit

/// Explicit shared Keychain access group for the two signed companion apps.
/// An absent/unexpanded build setting is a configuration error, never a
/// reason to stash secrets in defaults or CloudKit.
enum BridgeSharedKeychain {
    static var accessGroup: String? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TMBridgeKeychainGroup") as? String,
              group.hasSuffix(".com.california3.taskmanager.bridge.shared"), !group.contains("$(")
        else { return nil }
        return group
    }
    enum Failure: LocalizedError {
        case missingEntitlement, keychain(OSStatus), invalidKey
        var errorDescription: String? {
            switch self {
            case .missingEntitlement: "The shared Bridge Keychain is not configured."
            case .keychain: "The shared Bridge Keychain could not be accessed."
            case .invalidKey: "The Bridge encryption key is invalid."
            }
        }
    }

    private static func query(service: String, account: String) throws -> [CFString: Any] {
        guard let group = accessGroup else { throw Failure.missingEntitlement }
        var result: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: account, kSecAttrAccessGroup: group, kSecAttrSynchronizable: true]
        #if os(macOS)
        result[kSecUseDataProtectionKeychain] = true
        #endif
        return result
    }

    static func read(service: String, account: String) throws -> Data? {
        var attributes = try query(service: service, account: account)
        attributes[kSecReturnData] = true
        attributes[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure.keychain(status) }
        return data
    }

    static func write(service: String, account: String, data: Data) throws {
        let attributes = try query(service: service, account: account)
        let status = SecItemUpdate(attributes as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = attributes
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
            let add = SecItemAdd(item as CFDictionary, nil)
            if add == errSecDuplicateItem {
                let update = SecItemUpdate(attributes as CFDictionary, [kSecValueData: data] as CFDictionary)
                guard update == errSecSuccess else { throw Failure.keychain(update) }
            } else if add != errSecSuccess { throw Failure.keychain(add) }
        } else if status != errSecSuccess { throw Failure.keychain(status) }
    }

    private static let keyService = "com.california3.taskmanager.bridge-key.v1"
    static func bridgeKey(_ bridgeID: UUID) throws -> SymmetricKey? {
        guard let bytes = try read(service: keyService, account: bridgeID.uuidString) else { return nil }
        guard bytes.count == 32 else { throw Failure.invalidKey }
        return SymmetricKey(data: bytes)
    }

    #if DEBUG && os(macOS)
    /// The signed integration test generates a fresh random UUID. Remove only
    /// its own synthetic key after exercising real shared Keychain access.
    static func removeSyntheticTestKey(_ bridgeID: UUID) throws {
        let attributes = try query(service: keyService, account: bridgeID.uuidString)
        let status = SecItemDelete(attributes as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }
    #endif

    /// Only the host that owns this device-specific bridge UUID creates its
    /// key. Other devices wait for Keychain synchronization; never generate
    /// a competing key as a fallback.
    static func createHostKey(_ bridgeID: UUID) throws -> SymmetricKey {
        if let existing = try bridgeKey(bridgeID) { return existing }
        let key = SymmetricKey(size: .bits256)
        var attributes = try query(service: keyService, account: bridgeID.uuidString)
        attributes[kSecValueData] = key.withUnsafeBytes { Data($0) }
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try bridgeKey(bridgeID) { return existing }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        return key
    }
}
