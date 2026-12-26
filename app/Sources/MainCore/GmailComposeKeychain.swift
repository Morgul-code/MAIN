import Foundation
import Security

/// Separate Keychain item. No read-only credential is loaded, overwritten
/// or erased by this service; no draft body or recipient is persisted here.
@MainActor package struct GmailComposeKeychain {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.gmail.compose.v1." + namespace.scope }
    init(service: String) { self.service = service }
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "oauth-desktop-compose-refresh", kSecAttrSynchronizable: false]
    }
    package func load() throws -> GmailComposeCredential? {
        var request = query; request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 20_000,
              let value = try? JSONDecoder().decode(GmailComposeCredential.self, from: bytes), value.isValid else { throw GmailDraftIssue.storage }
        return value
    }
    package func save(_ credential: GmailComposeCredential) throws {
        guard credential.isValid else { throw GmailDraftIssue.storage }
        let bytes = try JSONEncoder().encode(credential)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query; insert[kSecValueData] = bytes; insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GmailDraftIssue.storage }
    }
    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GmailDraftIssue.storage }
    }
}

/// Process-independent, profile-scoped, atomic pending draft marker. Only a
/// random UUID is persisted; no credential, account, content or draft ID.
/// Never erased on disconnect, reset or ordinary credential replacement.
@MainActor final class GmailDraftKeychainLock: GmailDraftPendingLock {
    private let service: String
    init(namespace: ProfileNamespace) { service = "local.main.gmail.draft.pending.v1." + namespace.scope }
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "pending-operation", kSecAttrSynchronizable: false]
    }
    func pending() throws -> UUID? {
        var request = query; request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count == 36,
              let value = String(data: bytes, encoding: .utf8), let id = UUID(uuidString: value) else { throw GmailDraftIssue.storage }
        return id
    }
    func begin(_ id: UUID) throws {
        var insert = query
        insert[kSecValueData] = Data(id.uuidString.utf8)
        insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(insert as CFDictionary, nil)
        if status == errSecDuplicateItem { throw GmailDraftIssue.uncertain }
        guard status == errSecSuccess else { throw GmailDraftIssue.storage }
    }
    func clear(_ id: UUID) throws {
        // Read exact marker and persistent reference together, then delete
        // that item by reference (not just the shared service/account).
        var lookup = query
        lookup[kSecReturnData] = true; lookup[kSecReturnPersistentRef] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let result = item as? [CFString: Any],
              let bytes = result[kSecValueData] as? Data, bytes == Data(id.uuidString.utf8),
              let reference = result[kSecValuePersistentRef] as? Data else { throw GmailDraftIssue.storage }
        let deletion: [CFString: Any] = [kSecValuePersistentRef: reference]
        guard SecItemDelete(deletion as CFDictionary) == errSecSuccess else { throw GmailDraftIssue.storage }
    }
}
