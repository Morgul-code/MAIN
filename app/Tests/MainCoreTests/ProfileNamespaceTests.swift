import Foundation
import Security
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ProfileNamespaceTests {
    private func clean(_ namespace: ProfileNamespace) {
        // Delete only the randomly named synthetic test item's exact service.
        guard let data = try? Data(contentsOf: namespace.marker),
              let obj = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let raw = obj["id"] as? String, let id = UUID(uuidString:raw) else { return }
        let service = "local.main.daily.profile.v2." + namespace.scope + "." + id.uuidString.lowercased()
        let query: [CFString:Any] = [kSecClass:kSecClassGenericPassword,kSecAttrService:service,
                                    kSecAttrAccount:"development",kSecAttrSynchronizable:false]
        SecItemDelete(query as CFDictionary)
    }
    @Test func independentOrdinaryDirectoriesHaveIndependentKeysAndStableReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-profile-test-" + UUID().uuidString)
        let a = ProfileNamespace(directory:root.appendingPathComponent("A"))
        let b = ProfileNamespace(directory:root.appendingPathComponent("B"))
        defer { clean(a); clean(b); try? GeminiKeychain(namespace:a).erase(); try? GeminiKeychain(namespace:b).erase(); try? FileManager.default.removeItem(at:root) }
        let first = try a.openKeys(), second = try b.openKeys()
        #expect(a.scope != b.scope && a.accountService != b.accountService && a.geminiService != b.geminiService)
        #expect(first.owner != second.owner && first.scoped("test.v1") != second.scoped("test.v1"))
        let vaultA = GeminiKeychain(namespace:a), vaultB = GeminiKeychain(namespace:b)
        try vaultA.save("fixture-A-signing-key")
        #expect(try vaultB.load() == nil)
        try vaultB.save("fixture-B-signing-key")
        let loadedA = try vaultA.load(), loadedB = try vaultB.load()
        #expect(loadedA == "fixture-A-signing-key" && loadedB == "fixture-B-signing-key")
        let reopen = try ProfileNamespace(directory:a.directory).openKeys()
        #expect(reopen.owner == first.owner && reopen.scoped("test.v1") == first.scoped("test.v1"))
        let copied = ProfileNamespace(directory:root.appendingPathComponent("copied"))
        try FileManager.default.copyItem(at:a.directory,to:copied.directory)
        #expect(throws:DomainError.storage) { try copied.openKeys() }
    }
    @Test func missingIdentityNeverCreatesReplacementKeysInExistingProfile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-profile-test-" + UUID().uuidString)
        let namespace=ProfileNamespace(directory:root)
        defer { try? FileManager.default.removeItem(at:root) }
        try ProtectedFiles.prepare(root)
        try ProtectedFiles.write(Data("fixture".utf8),to:root.appendingPathComponent("existing.sealed"))
        #expect(throws:DomainError.storage) { try namespace.openKeys() }
        #expect(!FileManager.default.fileExists(atPath:namespace.marker.path))
    }
}
