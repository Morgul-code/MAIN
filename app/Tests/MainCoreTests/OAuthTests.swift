import Foundation
import Security
import CryptoKit
import Testing
@testable import MainCore

struct SignatureFixture {
    let signer: SecKey
    let jwks: Data
    let now = Date()
    init() throws {
        let params: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        guard let privateKey = SecKeyCreateRandomKey(params as CFDictionary, nil),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let data = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              data.count == 270 else { throw Failure.identity }
        signer = privateKey
        jwks = try JSONSerialization.data(withJSONObject: ["keys": [
            ["kid": "test-key", "kty": "RSA", "alg": "RS256",
             "n": data.subdata(in: 9..<265).url64, "e": data.suffix(3).url64]
        ]])
    }

    func make(_ nonce: String, overrides: [String: Any] = [:], algorithm: String = "RS256") throws -> String {
        var body: [String: Any] = ["nonce": nonce, "iss": SIWC.issuer, "sub": "synthetic", "aud": "issued",
                                   "exp": now.timeIntervalSince1970 + 500, "iat": now.timeIntervalSince1970 - 20]
        for (k,v) in overrides { body[k] = v }
        let header = try JSONSerialization.data(withJSONObject: ["alg": algorithm, "kid": "test-key"]).url64
        let input = try header + "." + JSONSerialization.data(withJSONObject: body).url64
        guard let signature = SecKeyCreateSignature(signer, .rsaSignatureMessagePKCS1v15SHA256,
                                                     Data(input.utf8) as CFData, nil) as Data?
        else { throw Failure.identity }
        return input + "." + signature.url64
    }
}

@MainActor struct OAuthTests {
    let request = SIWC.Attempt(hostID: Accounts().hostID, client: nil, port: 58421)

    @Test func dynamicAndPKCE() throws {
        let url = request.authorization(consent: false)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let params = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(params["client_id"] == SIWC.dynamic && params["agent_name_hint"] == "MAIN")
        #expect(params["code_challenge"] == Data(SHA256.hash(data: Data(request.verifier.utf8))).url64)
        #expect(params["code_challenge_method"] == "S256")
        #expect(!url.absoluteString.contains(request.verifier))
        let retry = SIWC.Attempt(hostID: request.hostID, client: "issued", port: 58422)
        #expect(request.state != retry.state && request.nonce != retry.nonce && request.verifier != retry.verifier)
        #expect(!retry.authorization(consent: false).absoluteString.contains("agent_name_hint"))
        let grant = try retry.callback(URL(string: retry.redirect + "?code=A%2BB&state=" + retry.state)!)
        let form = String(decoding: retry.exchange(grant).httpBody!, as: UTF8.self)
        #expect(form.contains("client_id=issued") && form.contains("code=A%2BB"))
        #expect(!form.contains("client_secret"))
        #expect(throws: Failure.callback) {
            try retry.callback(URL(string: retry.redirect + "?code=x&state=\(retry.state)&client_id=other")!)
        }
    }

    @Test func rejectionPaths() {
        let address = request.redirect
        let state = request.state
        #expect(throws: Failure.denied) {
            try request.callback(URL(string: address + "?state=\(state)&error=access_denied&code=x")!)
        }
        for value in ["?state=bad&error=access_denied","?state=\(state)&code=c",
                      "?state=\(state)&code=x&client_id=dynamic_agent_client",
                      "?state=\(state)&state=x&code=c&client_id=u",
                      "?state=\(state)&iss=invalid&code=c&client_id=u",
                      "/other?state=\(state)&code=c&client_id=u"] {
            #expect(throws: Failure.callback) { try request.callback(URL(string: address + value)!) }
        }
    }

    @Test func signaturesAndClaims() throws {
        let fixture = try SignatureFixture()
        func verify(_ jwt: String) throws -> String {
            try Identity.verify(jwt, keys: fixture.jwks, client: "issued", nonce: request.nonce).sub
        }
        let valid = try fixture.make(request.nonce)
        #expect(try verify(valid) == "synthetic")
        var parts = valid.split(separator: ".").map(String.init)
        var signature = Data(url64: parts[2])!
        signature[0] ^= 1
        parts[2] = signature.url64
        #expect(throws: Failure.identity) { try verify(parts.joined(separator: ".")) }
        #expect(throws: Failure.identity) { try verify(fixture.make(request.nonce, algorithm: "none")) }
        let invalid: [[String: Any]] = [
            ["iss": "https://example.invalid"], ["aud": "other"], ["azp": "other"], ["nonce": "wrong"],
            ["nonce": NSNull()], ["sub": ""], ["exp": fixture.now.timeIntervalSince1970 - 1],
            ["iat": fixture.now.timeIntervalSince1970 + 120], ["nbf": fixture.now.timeIntervalSince1970 + 60]
        ]
        for change in invalid {
            let token = try fixture.make(request.nonce, overrides: change)
            #expect(throws: Failure.identity) { try verify(token) }
        }
    }

    @Test func unverifiedNotSavedAndIdentityOnly() async throws {
        let http = StubHTTP(), vault = MemoryVault()
        let provider = PlanProvider(vault: vault, http: http)
        let fixture = try SignatureFixture()
        let grant = SIWC.Grant(code: UUID().uuidString, client: "issued")
        for nonce in ["bad", request.nonce] {
            try http.enqueue(["scope": "openid email", "id_token": try fixture.make(nonce)])
            try http.discovery()
            http.replies.append(.init(status: 200, body: fixture.jwks))
            if nonce == "bad" {
                await #expect(throws: Failure.identity) { try await provider.exchange(request, grant) }
                #expect(vault.saved == nil)
            } else {
                try await provider.exchange(request, grant)
                #expect(provider.loggedIn && !provider.permitted)
                await #expect(throws: Failure.scope) { try await provider.loadModels() }
            }
        }
        #expect(http.sent.count == 6)
    }

    @Test func loopbackAndBrowserCancellation() async throws {
        let loop = Loopback()
        let (attempt, grant) = try await loop.signIn(hostID: request.hostID, client: nil, consent: false) { url in
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let redirect = params.first { $0.name == "redirect_uri" }!.value!
            let state = params.first { $0.name == "state" }!.value!
            guard redirect.hasPrefix("http://127.0.0.1:") else { return false }
            Task {
                let callback = URL(string: redirect + "?state=\(state)&client_id=issued&code=test")!
                _ = try? await URLSession(configuration: .ephemeral).data(from: callback)
            }
            return true
        }
        #expect(attempt.port > 0 && grant.client == "issued")
        await #expect(throws: Failure.callback) {
            _ = try await Loopback().signIn(hostID: request.hostID, client: nil, consent: false) { _ in false }
        }
    }

    @Test func keychainDisposableRoundTrip() throws {
        let vault = Keychain(service: "local.main.test." + UUID().uuidString)
        let filter: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: vault.service]
        defer { SecItemDelete(filter as CFDictionary) }
        #expect(try vault.load() == nil)
        let record = Accounts()
        try vault.save(record)
        #expect(try vault.load()?.hostID == record.hostID)
        try vault.save(Accounts())
        #expect(try vault.load()?.hostID != record.hostID)
        #expect(SecItemDelete(filter as CFDictionary) == errSecSuccess)
        #expect(try vault.load() == nil)
    }
}
