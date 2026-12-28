import Foundation
import Security

/// One non-synchronizable local Keychain item per MAIN profile and keyed
/// provider. Loading is explicit; keyless never touches Keychain.
@MainActor package struct PublicWebSearchKeychain {
    private let service: String
    private let mode: PublicWebSearchMode
    package init(namespace: ProfileNamespace, mode: PublicWebSearchMode = .researcherKey) {
        self.mode = mode
        switch mode {
        case .researcherKey: service = "local.main.tavily.researcher.v1." + namespace.scope
        case .exaStarterKey: service = "local.main.exa.starter.v1." + namespace.scope
        case .keyless: service = "local.main.search.invalid." + namespace.scope
        }
    }
    init(service: String, mode: PublicWebSearchMode = .researcherKey) {
        self.service = service; self.mode = mode
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: mode == .exaStarterKey ? "starter-key" : "researcher-key", kSecAttrSynchronizable: false]
    }
    package func load(mode readMode: KeychainReadMode = .interactive) throws -> String? {
        guard mode.requiresKey else { throw PublicWebSearchIssue.credential }
        var request = query
        request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(readMode.applying(to: request) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 256,
              let key = String(data: bytes, encoding: .utf8), PublicWebSearchCredential.valid(key, mode: mode)
        else { throw PublicWebSearchIssue.credential }
        return key
    }
    package func save(_ key: String, confirmedFreeResearcherNoPayment: Bool) throws {
        guard mode == .researcherKey else { throw PublicWebSearchIssue.credential }
        try save(key, confirmedFreeNoPayment: confirmedFreeResearcherNoPayment)
    }
    package func save(_ key: String, confirmedFreeNoPayment: Bool) throws {
        _ = try PublicWebSearchCredential(key: key, mode: mode, confirmedFreeNoPayment: confirmedFreeNoPayment)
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
        guard mode.requiresKey else { throw PublicWebSearchIssue.credential }
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PublicWebSearchIssue.credential }
    }
}
