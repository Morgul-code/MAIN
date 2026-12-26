import Foundation
import Security

@MainActor package struct DriveKeychain {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.drive.metadata.readonly.v1." + namespace.scope }
    init(service: String) { self.service = service }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "oauth-desktop-refresh", kSecAttrSynchronizable: false]
    }

    package func load() throws -> DriveCredential? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 20_000,
              let value = try? JSONDecoder().decode(DriveCredential.self, from: bytes), value.isValid else {
            throw DriveIssue.storage
        }
        return value
    }

    package func save(_ credential: DriveCredential) throws {
        guard credential.isValid else { throw DriveIssue.storage }
        let bytes = try JSONEncoder().encode(credential)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = bytes
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DriveIssue.storage }
    }

    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw DriveIssue.storage }
    }
}
