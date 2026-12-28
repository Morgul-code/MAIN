import Foundation
import Security

/// Separate, device-local pending markers for the new write kinds. A marker
/// survives termination, account changes and uncertain responses. It stores
/// only a random operation UUID, not a task, event, secret or profile record.
@MainActor package struct AgentWriteKeychain: AgentServiceWriteLock {
    private let service: String
    package init(namespace: ProfileNamespace) {
        service = "local.main.agent.writes.v1." + namespace.scope
    }
    init(service: String) { self.service = service }

    private func query(_ kind: AgentServiceWriteKind) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: kind.rawValue, kSecAttrSynchronizable: false]
    }

    private func marker(_ kind: AgentServiceWriteKind, mode: KeychainReadMode = .interactive) throws -> Data? {
        var lookup = query(kind)
        lookup[kSecReturnData] = true; lookup[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(mode.applying(to: lookup) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              bytes.count == 36, let text = String(data: bytes, encoding: .utf8), UUID(uuidString: text) != nil
        else { throw AgentServiceWriteIssue.storage }
        return bytes
    }

    package func hasPending(_ kind: AgentServiceWriteKind) throws -> Bool { try marker(kind, mode: .silent) != nil }

    func begin(_ kind: AgentServiceWriteKind) throws -> UUID {
        guard kind != .todoistCreate else { throw AgentServiceWriteIssue.invalid } // existing create vault owns that marker
        let id = UUID()
        var insert = query(kind)
        insert[kSecValueData] = Data(id.uuidString.utf8)
        insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(insert as CFDictionary, nil)
        if status == errSecDuplicateItem { throw AgentServiceWriteIssue.pending }
        guard status == errSecSuccess else { throw AgentServiceWriteIssue.storage }
        return id
    }

    func finish(_ kind: AgentServiceWriteKind, id: UUID) throws {
        guard try marker(kind) == Data(id.uuidString.utf8) else { throw AgentServiceWriteIssue.storage }
        try resolve(kind)
    }

    /// Exposed only as the owner's manual reconciliation command, never as
    /// a retry or automatic timeout/reset.
    package func resolve(_ kind: AgentServiceWriteKind) throws {
        guard kind != .todoistCreate else { throw AgentServiceWriteIssue.invalid }
        let status = SecItemDelete(query(kind) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AgentServiceWriteIssue.storage }
    }
}
