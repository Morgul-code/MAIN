import Foundation
import Testing
@testable import MainCore

@MainActor struct OpenRouterKeychainTests {
    @Test func validateOpaquePrintableCredentialWithoutLeakingError() throws {
        for invalid in ["", "short", "fixture-key\n", "fixture key", "fixture!123", String(repeating: "x", count: 513)] {
            #expect(!OpenRouterKeychain.isValidKey(invalid))
            let vault = OpenRouterKeychain(service: "local.main.openrouter.synthetic.test." + UUID().uuidString)
            #expect(throws: OpenRouterKeychain.Issue.invalidKey) { try vault.save(invalid) }
        }
        #expect(OpenRouterKeychain.isValidKey("fixture-" + UUID().uuidString))
    }

    @Test func separateProfileCredentialLifecycle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-openrouter-vault-" + UUID().uuidString)
        let a = ProfileNamespace(directory: root.appendingPathComponent("A"))
        let b = ProfileNamespace(directory: root.appendingPathComponent("B"))
        let first = OpenRouterKeychain(namespace: a), second = OpenRouterKeychain(namespace: b)
        defer { try? first.erase(); try? second.erase(); try? FileManager.default.removeItem(at: root) }
        let one = "fixture-" + UUID().uuidString, two = "fixture-" + UUID().uuidString
        #expect(try first.load() == nil)
        #expect(try second.load() == nil)
        try first.save(one)
        #expect(try first.load() == one)
        #expect(try second.load() == nil)
        try second.save(two)
        try first.save(two)
        #expect(try OpenRouterKeychain(namespace: ProfileNamespace(directory: a.directory)).load(mode: .silent) == two)
        try first.erase()
        #expect(try first.load() == nil)
        #expect(try second.load() == two)
        try first.erase()
    }
}
