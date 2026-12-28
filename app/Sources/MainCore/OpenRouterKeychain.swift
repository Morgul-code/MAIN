import Foundation
import Security

/// One non-synchronizable, device-local item per ordinary MAIN profile.
/// Never enters Workspace, chat history, backup, diagnostics, or Git.
@MainActor package struct OpenRouterKeychain {
    package enum Issue: Error, Equatable, Sendable {
        case invalidKey, storage
    }

    private let service: String
    package init(namespace: ProfileNamespace) {
        service = "local.main.openrouter.free.v1." + namespace.scope
    }
    init(service: String) { self.service = service }

    /// Reject control characters, whitespace, and oversized inputs before
    /// any write. Authentication itself is a separate explicit provider check.
    package static func isValidKey(_ key: String) -> Bool {
        (10...512).contains(key.utf8.count) && key.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || [45, 95, 46].contains($0)
        }
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "development-key", kSecAttrSynchronizable: false]
    }

    package func load(mode readMode: KeychainReadMode = .interactive) throws -> String? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(readMode.applying(to: request) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              bytes.count <= 512, let key = String(data: bytes, encoding: .utf8),
              Self.isValidKey(key) else { throw Issue.storage }
        return key
    }

    package func save(_ key: String) throws {
        guard Self.isValidKey(key) else { throw Issue.invalidKey }
        let bytes = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = bytes
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Issue.storage }
    }

    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Issue.storage }
    }
}
