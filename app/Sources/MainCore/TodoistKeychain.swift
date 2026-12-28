import Foundation
import Security

/// Device-local credential separated from model credentials and profile exports.
/// Legacy plain-token items remain read-only until explicit owner opt-in.
@MainActor package struct TodoistKeychain: TodoistCreationVault {
    private let service: String
    package init(namespace: ProfileNamespace) { service = "local.main.daily.todoist.v1." + namespace.scope }
    private var query: [CFString: Any] { item("personal-token") }
    private var pendingQuery: [CFString: Any] { item("task-write-pending") }
    private func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: account, kSecAttrSynchronizable: false]
    }

    private struct Stored: Codable {
        let version: Int
        let token: String
        var allowsCreate: Bool

        init(_ token: String, allowsCreate: Bool = false) {
            version = 1; self.token = token; self.allowsCreate = allowsCreate
        }
    }

    private func data(_ lookup: [CFString: Any], mode: KeychainReadMode = .interactive) throws -> Data? {
        var request = lookup
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(mode.applying(to: request) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count <= 4096 else { throw Failure.storage }
        return bytes
    }

    private func credential(mode: KeychainReadMode = .interactive) throws -> Stored? {
        guard let bytes = try data(query, mode: mode) else { return nil }
        if let stored = try? JSONDecoder().decode(Stored.self, from: bytes) {
            guard stored.version == 1, TodoistReader.validToken(stored.token) else { throw Failure.storage }
            return stored
        }
        // v1 read-only saved string. Reading it does not grant writes.
        guard let token = String(data: bytes, encoding: .utf8), TodoistReader.validToken(token) else { throw Failure.storage }
        return Stored(token)
    }

    package func load() throws -> String? { try load(mode: .interactive) }
    package func load(mode: KeychainReadMode) throws -> String? { try credential(mode: mode)?.token }

    package struct Status: Equatable, Sendable {
        package let saved: Bool
        package let allowsCreate: Bool
        package let pending: Bool
    }

    /// The status UI needs only one credential read, not two. A failure
    /// checking the pending gate is not interpreted as an absent gate.
    package func status(mode: KeychainReadMode = .silent) throws -> Status {
        let entry = try credential(mode: mode)
        let pending = try data(pendingQuery, mode: mode) != nil
        return .init(saved: entry != nil, allowsCreate: entry?.allowsCreate == true, pending: pending)
    }
    package func taskCreationAllowed() throws -> Bool { try credential()?.allowsCreate == true }
    package func hasPendingTaskCreation() throws -> Bool { try hasPendingTaskCreation(mode: .interactive) }
    package func hasPendingTaskCreation(mode: KeychainReadMode) throws -> Bool {
        try data(pendingQuery, mode: mode) != nil
    }

    private func store(_ entry: Stored) throws {
        let bytes = try JSONEncoder().encode(entry)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = bytes
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.storage }
    }

    package func save(_ token: String) throws {
        guard TodoistReader.validToken(token) else { throw TodoistIssue.token }
        // Reconnecting the same credential retains its explicit opt-in, but
        // a different account always defaults to read-only.
        let old = try credential()
        try store(Stored(token, allowsCreate: old?.token == token && old?.allowsCreate == true))
    }

    package func setTaskCreationAllowed(_ allowed: Bool) throws {
        guard var entry = try credential() else { throw TodoistWriteIssue.optIn }
        entry.allowsCreate = allowed
        try store(entry)
    }

    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
        // Keep an ambiguous pending marker even if the token is removed.
    }

    func beginTaskCreation() throws -> TodoistCreationTicket {
        guard let entry = try credential(), entry.allowsCreate else { throw TodoistWriteIssue.optIn }
        let ticket = TodoistCreationTicket(token: entry.token, id: UUID())
        var insert = pendingQuery
        insert[kSecValueData] = Data(ticket.id.uuidString.utf8)
        insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        // Atomic unique item insertion protects against simultaneous commands,
        // including a second process using the same profile namespace.
        let status = SecItemAdd(insert as CFDictionary, nil)
        if status == errSecDuplicateItem { throw TodoistWriteIssue.pending }
        guard status == errSecSuccess else { throw Failure.storage }
        return ticket
    }

    func finishTaskCreation(_ ticket: TodoistCreationTicket) throws {
        guard let marker = try data(pendingQuery), marker == Data(ticket.id.uuidString.utf8) else { throw Failure.storage }
        try resolvePendingTaskCreation()
    }

    /// The caller must expose this only as a manual acknowledgement after the
    /// owner checks Todoist, never as automatic retry or a timeout cleanup.
    package func resolvePendingTaskCreation() throws {
        let status = SecItemDelete(pendingQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
    }
}

extension TodoistChatWrite {
    package static func perform(_ source: String, namespace: ProfileNamespace) async -> String {
        await perform(source, vault: TodoistKeychain(namespace: namespace), writer: TodoistTaskWriter())
    }
}
