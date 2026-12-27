import Foundation
import Security

/// One non-synchronizable local Keychain item per MAIN profile. Loading is
/// explicit and only for the opt-in Researcher path; keyless never touches it.
@MainActor package struct PublicWebSearchKeychain {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.tavily.researcher.v1." + namespace.scope }
    init(service: String) { self.service = service }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "researcher-key", kSecAttrSynchronizable: false]
    }
    package func load() throws -> String? {
        var request = query
        request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 256,
              let key = String(data: bytes, encoding: .utf8), PublicWebSearchCredential.valid(key)
        else { throw PublicWebSearchIssue.credential }
        return key
    }
    package func save(_ key: String, confirmedFreeResearcherNoPayment: Bool) throws {
        _ = try PublicWebSearchCredential(key: key, confirmedFreeResearcherNoPayment: confirmedFreeResearcherNoPayment)
        let bytes = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = bytes
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PublicWebSearchIssue.credential }
    }
    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PublicWebSearchIssue.credential }
    }
}
