import Foundation
import Security
import Testing
@testable import MainCore

@MainActor struct TodoistKeychainTests {
    @Test func versionedOptInAndPersistentUncertainGateSurviveReopen() throws {
        let namespace = ProfileNamespace(directory: FileManager.default.temporaryDirectory.appendingPathComponent("main-todoist-synthetic-" + UUID().uuidString))
        let first = TodoistKeychain(namespace: namespace)
        let second = TodoistKeychain(namespace: namespace)
        defer { try? first.resolvePendingTaskCreation(); try? first.erase() }
        // Seed the exact legacy format to verify upgrade is safe.
        let token = String(repeating: "a", count: 40)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "local.main.daily.todoist.v1." + namespace.scope,
            kSecAttrAccount: "personal-token", kSecAttrSynchronizable: false,
            kSecValueData: Data(token.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        #expect(SecItemAdd(query as CFDictionary, nil) == errSecSuccess)
        #expect(try first.load() == token)
        #expect(try first.load(mode: .silent) == token)
        let before = try first.status()
        #expect(before.saved && !before.allowsCreate && !before.pending)
        #expect(try !first.taskCreationAllowed())
        #expect(throws: TodoistWriteIssue.optIn) { try first.beginTaskCreation() }
        try first.setTaskCreationAllowed(true)
        #expect(try second.taskCreationAllowed())
        let ticket = try first.beginTaskCreation()
        #expect(ticket.token == token)
        #expect(try second.hasPendingTaskCreation())
        let after = try second.status()
        #expect(after.saved && after.allowsCreate && after.pending)
        #expect(throws: TodoistWriteIssue.pending) { try second.beginTaskCreation() }
        try first.finishTaskCreation(ticket)
        #expect(try !second.hasPendingTaskCreation())
        _ = try second.beginTaskCreation()
        try first.erase()
        #expect(try second.hasPendingTaskCreation())
        try first.save(String(repeating: "b", count: 40))
        #expect(try !second.taskCreationAllowed())
        try first.setTaskCreationAllowed(true)
        #expect(throws: TodoistWriteIssue.pending) { try second.beginTaskCreation() }
        try second.resolvePendingTaskCreation()
        #expect(try !first.hasPendingTaskCreation())
    }
}
