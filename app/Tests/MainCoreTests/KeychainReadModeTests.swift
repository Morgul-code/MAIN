import Foundation
import Security
import Testing
@testable import MainCore

@MainActor struct KeychainReadModeTests {
    @Test func passiveQueryOnlyAddsAuthenticationPolicy() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "local.main.synthetic.policy",
            kSecAttrAccount: "fixture",
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        let active = KeychainReadMode.interactive.applying(to: query)
        #expect(active[kSecUseAuthenticationUI] == nil)
        #expect(active.count == query.count)
        let passive = KeychainReadMode.silent.applying(to: query)
        #expect(passive.count == query.count + 1)
        #expect((passive[kSecUseAuthenticationUI] as? String) == (kSecUseAuthenticationUIFail as String))
        #expect((passive[kSecAttrService] as? String) == "local.main.synthetic.policy")
        #expect(passive[kSecAttrAccess] == nil)
        #expect(passive[kSecValueData] == nil)
        #expect(query[kSecUseAuthenticationUI] == nil)
    }

    @Test func gmailSilentRestoreReadsOnlyOwnSyntheticItem() throws {
        let vault = GmailKeychain(service: "local.main.synthetic.gmail.quiet." + UUID().uuidString)
        let other = GmailKeychain(service: "local.main.synthetic.gmail.quiet." + UUID().uuidString)
        defer { try? vault.erase(); try? other.erase() }
        let config = try GmailDesktopConfig(clientID: "fixture-quiet.apps.googleusercontent.com", clientSecret: "fixture-secret")
        let credential = GmailCredential(config: config, refreshToken: String(repeating: "a", count: 40))
        try vault.save(credential)
        #expect(try vault.load(mode: .silent) == credential)
        #expect(try other.load(mode: .silent) == nil)
        try vault.erase()
        #expect(try vault.load(mode: .silent) == nil)
    }
}
