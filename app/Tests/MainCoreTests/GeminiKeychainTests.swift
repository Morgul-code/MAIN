import Foundation
import Testing
@testable import MainCore

@MainActor struct GeminiKeychainTests {
    @Test func isolatedCredentialLifecycleAndExplicitDeletion() throws {
        let vault = GeminiKeychain(service: "local.main.gemini.synthetic.test." + UUID().uuidString)
        defer { try? vault.erase() }
        let one = "fixture-" + UUID().uuidString, two = "fixture-" + UUID().uuidString
        #expect(try vault.load() == nil)
        #expect(throws: GeminiProbe.Issue.invalidKey) { try vault.save("bad\n") }
        try vault.save(one); #expect(try vault.load() == one)
        try vault.save(two); #expect(try vault.load() == two)
        try vault.erase(); #expect(try vault.load() == nil)
        try vault.erase()
    }
}
