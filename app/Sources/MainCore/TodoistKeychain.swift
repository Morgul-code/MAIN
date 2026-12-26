import Foundation
import Security

/// Optional, device-local credential separated from all model credentials and
/// profile exports. The token can be full-access; only TodoistReader uses it.
@MainActor package struct TodoistKeychain {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.daily.todoist.v1." + namespace.scope }
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "personal-token", kSecAttrSynchronizable: false]
    }
    package func load() throws -> String? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let token = String(data: data, encoding: .utf8), TodoistReader.validToken(token) else { throw Failure.storage }
        return token
    }
    package func save(_ token: String) throws {
        guard TodoistReader.validToken(token) else { throw TodoistIssue.token }
        let data = Data(token.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = data
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.storage }
    }
    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
    }
}
