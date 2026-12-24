import Foundation
import Security

struct Login: Codable {
    let access, refresh, idToken, nonce: String
    let expires: Date
    let scopes: Set<String>
    var permitsPlan: Bool { SIWC.direct.isSubset(of: scopes) }
}

struct Registration: Codable {
    let client, subject: String
    var login: Login?
    var rememberConsent: Bool?
    var preferredModel: String?
}

struct Accounts: Codable {
    var hostID = "urn:uuid:" + UUID().uuidString.lowercased()
    var registrations: [Registration] = []
    var selected: Int?
    var welcomed = false

    var current: Registration? {
        guard let selected, registrations.indices.contains(selected) else { return nil }
        return registrations[selected]
    }
}

@MainActor protocol Vault {
    func load() throws -> Accounts?
    func save(_ accounts: Accounts) throws
}

@MainActor struct Keychain: Vault {
    var service = "local.main.m0.accounts.v1"
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: "registrations", kSecAttrSynchronizable: false]
    }

    func load() throws -> Accounts? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let accounts = try? JSONDecoder().decode(Accounts.self, from: data)
        else { throw Failure.storage }
        return accounts
    }

    func save(_ accounts: Accounts) throws {
        let data = try JSONEncoder().encode(accounts)
        let change = [kSecValueData: data]
        var status = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData] = data
            insert[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.storage }
    }
}
