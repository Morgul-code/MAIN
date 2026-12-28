import Foundation
import Security
import CryptoKit

/// Separate device-local item, never part of MAIN's ChatGPT account vault,
/// database, exported profile, backup, synchronization, or diagnostic logs.
@MainActor package struct GeminiKeychain {
    private let service: String
    package init() { service = "local.main.gemini.synthetic.v1" }
    init(service: String) { self.service = service }
    package init(namespace: ProfileNamespace) { service = namespace.geminiService }
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "development-key", kSecAttrSynchronizable: false]
    }

    package struct SavedCredential: Sendable {
        package let key: String
        package let freeTierConfirmed: Bool
    }

    // Keep the existing password bytes unchanged for older builds. The
    // versioned confirmation is bound to the exact key and Keychain service
    // (the profile namespace), not a global flag or permission to share data.
    private func confirmation(_ key: String) -> Data {
        let input = "main.gemini.free-tier.no-billing.v1\0" + service + "\0" + key
        return Data(SHA256.hash(data: Data(input.utf8)))
    }

    package func loadCredential(mode: KeychainReadMode = .interactive) throws -> SavedCredential? {
        var request = query
        request[kSecReturnAttributes] = true
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(mode.applying(to: request) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let attributes = item as? [CFString: Any],
              let data = attributes[kSecValueData] as? Data,
              let key = String(data: data, encoding: .utf8), GeminiProbe.isValidKey(key) else { throw GeminiProbe.Issue.keychain }
        let proof = attributes[kSecAttrGeneric] as? Data
        return .init(key: key, freeTierConfirmed: proof == confirmation(key))
    }

    package func load(mode: KeychainReadMode = .interactive) throws -> String? { try loadCredential(mode: mode)?.key }

    package func save(_ key: String) throws {
        guard GeminiProbe.isValidKey(key) else { throw GeminiProbe.Issue.invalidKey }
        // Saving the same credential is not a new account/project. Changing it
        // atomically clears the proof with the value replacement.
        if try loadCredential()?.key == key { return }
        let data = Data(key.utf8), revoked = Data([0])
        let attributes: [CFString: Any] = [kSecValueData: data, kSecAttrGeneric: revoked]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = data
            insert[kSecAttrGeneric] = revoked
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw GeminiProbe.Issue.keychain }
    }

    package func setFreeTierConfirmed(_ confirmed: Bool, for key: String) throws {
        guard GeminiProbe.isValidKey(key), try loadCredential()?.key == key else { throw GeminiProbe.Issue.keychain }
        // This updates the attestation only, never creates/replaces a key. Even
        // if another process replaces the item concurrently, a stale proof
        // cannot confirm a different key when the item is read.
        let proof = confirmed ? confirmation(key) : Data([0])
        let status = SecItemUpdate(query as CFDictionary, [kSecAttrGeneric: proof] as CFDictionary)
        guard status == errSecSuccess, let current = try loadCredential(),
              current.key == key, current.freeTierConfirmed == confirmed else { throw GeminiProbe.Issue.keychain }
    }

    package func erase() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GeminiProbe.Issue.keychain }
    }
}
