import Foundation
import Security

/// Separate device-local item, never part of MAIN's ChatGPT account vault,
/// database, exported profile, backup, synchronization, or diagnostic logs.
@MainActor package struct GeminiKeychain {
    private let service: String
    package init() { service = "local.main.gemini.synthetic.v1" }
    init(service: String) { self.service = service }
    package init(namespace: ProfileNamespace) { service = namespace.geminiService }
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "development-key", kSecAttrSynchronizable: false]
    }
    package func load() throws -> String? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), GeminiProbe.isValidKey(key) else { throw GeminiProbe.Issue.keychain }
        return key
    }
    package func save(_ key: String) throws {
        guard GeminiProbe.isValidKey(key) else { throw GeminiProbe.Issue.invalidKey }
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = data
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GeminiProbe.Issue.keychain }
    }
    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GeminiProbe.Issue.keychain }
    }
}
