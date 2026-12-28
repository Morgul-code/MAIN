import Foundation
import Security

@MainActor package struct GmailKeychain {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.gmail.readonly.v1." + namespace.scope }
    init(service: String) { self.service = service }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "oauth-desktop-refresh", kSecAttrSynchronizable: false]
    }

    package func load(mode readMode: KeychainReadMode = .interactive) throws -> GmailCredential? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(readMode.applying(to: request) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 20_000,
              let value = try? JSONDecoder().decode(GmailCredential.self, from: bytes), value.isValid else {
            throw GmailIssue.storage
        }
        return value
    }

    package func save(_ credential: GmailCredential) throws {
        guard credential.isValid else { throw GmailIssue.storage }
        let bytes = try JSONEncoder().encode(credential)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = bytes
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GmailIssue.storage }
    }

    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GmailIssue.storage }
    }
}
