import Foundation
import Security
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

    @Test func legacySavedKeyNeedsOneConfirmationAndReopensWithoutChangingPasswordBytes() throws {
        let service = "local.main.gemini.synthetic.legacy-test." + UUID().uuidString
        let vault = GeminiKeychain(service: service)
        defer { try? vault.erase() }
        let key = "fixture-" + UUID().uuidString
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: "development-key", kSecAttrSynchronizable: false]
        var insert = query
        insert[kSecValueData] = Data(key.utf8)
        insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #expect(SecItemAdd(insert as CFDictionary, nil) == errSecSuccess)
        #expect(try vault.loadCredential()?.key == key)
        #expect(try vault.loadCredential()?.freeTierConfirmed == false)
        try vault.setFreeTierConfirmed(true, for: key)
        let reopened = GeminiKeychain(service: service)
        #expect(try reopened.loadCredential(mode: .silent)?.freeTierConfirmed == true)
        // Older versions still receive the original plain UTF-8 Keychain item.
        var request = query; request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        #expect(SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess)
        #expect((item as? Data) == Data(key.utf8))
        try reopened.save(key)
        #expect(try reopened.loadCredential()?.freeTierConfirmed == true)
        try reopened.setFreeTierConfirmed(false, for: key)
        #expect(try vault.loadCredential()?.freeTierConfirmed == false)
    }

    @Test func confirmationDoesNotCarryToAnotherKeyServiceOrDeletedItem() throws {
        let one = GeminiKeychain(service: "local.main.gemini.synthetic.test." + UUID().uuidString)
        let two = GeminiKeychain(service: "local.main.gemini.synthetic.test." + UUID().uuidString)
        defer { try? one.erase(); try? two.erase() }
        let first = "fixture-" + UUID().uuidString, second = "fixture-" + UUID().uuidString
        try one.save(first); try two.save(first)
        try one.setFreeTierConfirmed(true, for: first)
        #expect(try two.loadCredential()?.freeTierConfirmed == false)
        try one.save(second)
        #expect(try one.loadCredential()?.freeTierConfirmed == false)
        #expect(throws: GeminiProbe.Issue.keychain) { try one.setFreeTierConfirmed(true, for: first) }
        try one.save(first)
        #expect(try one.loadCredential()?.freeTierConfirmed == false)
        try one.setFreeTierConfirmed(true, for: first)
        try one.erase(); try one.save(first)
        #expect(try one.loadCredential()?.freeTierConfirmed == false)
    }

}
