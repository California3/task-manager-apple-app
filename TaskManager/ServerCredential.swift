import Foundation
import Security

enum ServerCredential {
    private static let service = Bundle.main.bundleIdentifier ?? "com.taskmanager.ios"

    static func read(_ server: String) throws -> String {
        var query = attributes(server)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let secret = String(data: data, encoding: .utf8) else {
            throw KeychainError()
        }
        return secret
    }

    static func save(_ token: String, for server: String) throws {
        let query = attributes(server)
        if token.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError()
            }
            return
        }

        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw KeychainError() }
        } else if status != errSecSuccess {
            throw KeychainError()
        }
    }

    private static func attributes(_ server: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: server
        ]
    }

    private struct KeychainError: LocalizedError {
        var errorDescription: String? { "The server token could not be accessed in Keychain." }
    }
}
