import Foundation
@testable import MainCore

@MainActor final class StubHTTP: Transport {
    var replies: [Reply] = []
    var sent: [URLRequest] = []
    var linesToSend: [String] = []
    var error: Error?
    var delay = Duration.zero

    func enqueue(_ json: Any, status: Int = 200) throws {
        replies.append(Reply(status: status, body: try JSONSerialization.data(withJSONObject: json)))
    }
    func fetch(_ request: URLRequest) async throws -> Reply {
        sent.append(request)
        if let error { throw error }
        guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        sent.append(request)
        if let error { throw error }
        for line in linesToSend {
            try await Task.sleep(for: delay)
            if try read(line) { return }
        }
        throw Failure.interrupted
    }

    func discovery() throws {
        try enqueue(["issuer": SIWC.issuer, "jwks_uri": SIWC.issuer + "/.well-known/jwks.json",
                     "revocation_endpoint": SIWC.issuer + "/api/accounts/oauth/revoke"])
    }
    func catalog() throws {
        try enqueue(["models": [
            ["slug": "one", "display_name": "Visible", "visibility": "list"],
            ["slug": "hidden", "display_name": "Hidden", "visibility": "hide"]
        ]])
    }
    func localCatalog(digest: String = LocalProvider.digest) throws {
        try enqueue(["models": [["name": LocalProvider.tag, "digest": digest]]])
    }
}

@MainActor final class MemoryVault: Vault {
    var saved: Accounts?
    init(_ saved: Accounts? = nil) { self.saved = saved }
    func load() throws -> Accounts? { saved }
    func save(_ accounts: Accounts) throws { saved = accounts }

    // Only opaque random test data, never a real credential.
    static func signedIn(expires: TimeInterval = 1800, scopes: Set<String> = SIWC.direct) -> MemoryVault {
        let session = Login(access: UUID().uuidString, refresh: UUID().uuidString, idToken: UUID().uuidString,
                            nonce: UUID().uuidString, expires: Date().addingTimeInterval(expires), scopes: scopes)
        return MemoryVault(Accounts(registrations: [
            Registration(client: "issued", subject: "synthetic", login: session)
        ], selected: 0))
    }
}
