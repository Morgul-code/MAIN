import Foundation
import Testing
@testable import MainCore

@MainActor struct ProviderTests {
    private let input = [Turn(role: .user, content: "Тест")]
    private let delta = #"data: {"type":"response.output_text.delta","delta":"Текст"}"#

    private func ready(_ http: StubHTTP) async throws -> PlanProvider {
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        return plan
    }

    @Test func noPermissionNoRequest() async throws {
        for scopes in [Set<String>(), ["resource.invoke"], SIWC.direct] {
            let http = StubHTTP()
            let plan = PlanProvider(vault: MemoryVault.signedIn(scopes: scopes), http: http)
            try plan.restore()
            let failure: Failure = scopes == SIWC.direct ? .budget : .scope
            await #expect(throws: failure) { try await plan.loadModels() }
            await #expect(throws: failure) { try await plan.stream(input) { _ in } }
            #expect(http.sent.isEmpty)
        }
    }

    @Test func catalogAndCompletedResponse() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        #expect(plan.models.map(\.slug) == ["one"])
        http.linesToSend = ["event: response.output_text.delta", delta,
                            #"data: {"type":"response.completed","response":{"usage":{"total_tokens":19}}}"#]
        var text = ""
        try await plan.stream(input) { text += $0 }
        #expect(text == "Текст" && plan.usage == 19)
        #expect(http.sent.map { $0.url!.absoluteString } ==
                ["https://api.openai.com/v1/models", "https://api.openai.com/v1/responses"])
        let body = try JSONSerialization.jsonObject(with: http.sent.last!.httpBody!) as! [String: Any]
        #expect(body["store"] as? Bool == false && body["stream"] as? Bool == true)
        #expect(Set(body.keys) == ["model", "input", "instructions", "store", "stream"])
        #expect(body["model"] as? String == "one")
    }

    @Test func lateQuotaPausesAndDiscardsErrorText() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        let sentinel = UUID().uuidString
        http.linesToSend = [delta, "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"message\":\"\(sentinel)\"}}}"]
        let chat = Dialogue(plan)
        chat.draft = "test"
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .failed(.quota))
        #expect(chat.exchanges.last?.answer == "Текст")
        #expect(!Failure.quota.message.contains(sentinel) && plan.paused)
        chat.draft = "test"
        #expect(chat.send() == nil && http.sent.count == 2)
    }

    @Test func cancelPlanStreamAfterDeltaAndRetryWithCleanContext() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        http.delay = .milliseconds(40)
        http.linesToSend = Array(repeating: delta, count: 10)
        let chat = Dialogue(plan)
        chat.draft = "Не переносить"
        let task = chat.send()
        for _ in 0..<100 {
            if chat.exchanges.last?.answer.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(chat.streaming && chat.exchanges.last?.answer.isEmpty == false)
        chat.stop()
        await task?.value
        #expect(!plan.busy && !chat.streaming)
        #expect(chat.exchanges.last?.state == .failed(.cancelled))
        http.delay = .zero
        http.linesToSend = [delta, #"data: {"type":"response.completed"}"#]
        chat.draft = "Начать заново"
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .complete)
        let body = try JSONSerialization.jsonObject(with: http.sent.last!.httpBody!) as! [String: Any]
        let turns = try #require(body["input"] as? [[String: String]])
        #expect(turns == [["role": "user", "content": "Начать заново"]])
    }

    @Test func incompleteCatalogNeverInvokesResponses() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.enqueue(["models": [["slug": "one", "display_name": "A", "visibility": "hide"]]])
        await #expect(throws: Failure.unsupported) { try await plan.loadModels() }
        await #expect(throws: Failure.unsupported) { try await plan.stream(input) { _ in } }
        #expect(http.sent.count == 1 && http.sent[0].url?.path == "/v1/models")
    }

    @Test func switchingRegistrationsRequiresNewConsentAndCatalog() async throws {
        let http = StubHTTP(), vault = MemoryVault.signedIn()
        vault.saved?.registrations.append(.init(client: "alternate", subject: "synthetic", login: nil))
        let plan = PlanProvider(vault: vault, http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        try plan.select(1)
        #expect(!plan.loggedIn && !plan.confirmed && plan.models.isEmpty)
        await #expect(throws: Failure.expired) { try await plan.loadModels() }
        try plan.select(0)
        #expect(plan.loggedIn && !plan.confirmed && plan.models.isEmpty)
        #expect(http.sent.count == 1)
    }

    @Test func permissionRemovedDuringRotation() async throws {
        let http = StubHTTP(), vault = MemoryVault.signedIn(expires: -1)
        let plan = PlanProvider(vault: vault, http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.enqueue(["access_token": UUID().uuidString, "refresh_token": UUID().uuidString,
                          "token_type": "Bearer", "expires_in": 3600, "scope": "openid"])
        await #expect(throws: Failure.scope) { try await plan.loadModels() }
        #expect(!plan.permitted && !plan.confirmed)
        #expect(http.sent.count == 1 && http.sent[0].url == SIWC.token)
    }

    @Test func networkAndIncompleteResponses() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        for lines in [[delta], [delta, "data: [DONE]"], [#"data: {"type":"response.incomplete"}"#]] {
            http.linesToSend = lines
            await #expect(throws: Failure.interrupted) { try await plan.stream(input) { _ in } }
        }
        http.error = URLError(.notConnectedToInternet)
        await #expect(throws: Failure.offline) { try await plan.stream(input) { _ in } }
        #expect(plan.loggedIn && !plan.busy && http.sent.count == 5)
    }

    @Test func failureMapping() {
        #expect(Failure.remote(429, nil) == .quota)
        #expect(Failure.remote(403, nil) == .restricted)
        #expect(Failure.remote(401, nil) == .expired)
        #expect(Failure.remote(503, nil) == .provider)
        #expect(Failure.remote(400, "subscription_sharing_unsupported_capability") == .unsupported)
        #expect(Failure.remote(403, "chatpass_v2_scope_not_authorized") == .scope)
        #expect(Failure.safe(NSError(domain: "sensitive", code: 123)) == .provider)
    }

    @Test func refreshAndRestart() async throws {
        let http = StubHTTP(), vault = MemoryVault.signedIn(expires: -10)
        let plan = PlanProvider(vault: vault, http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        let previous = vault.saved!.current!.login!.refresh
        try http.enqueue(["access_token": UUID().uuidString, "refresh_token": UUID().uuidString,
                          "token_type": "Bearer", "expires_in": 3600, "scope": SIWC.scopes])
        try http.catalog()
        try await plan.loadModels()
        let newSession = PlanProvider(vault: vault, http: http)
        try newSession.restore()
        #expect(newSession.loggedIn && !newSession.confirmed)
        #expect(vault.saved?.current?.login?.refresh != previous)
        let refreshForm = String(decoding: http.sent.first!.httpBody!, as: UTF8.self)
        #expect(refreshForm.contains("grant_type=refresh_token") && !refreshForm.contains("scope="))
        #expect(http.sent.count == 2)
    }

    @Test func invalidRefreshAndTemporaryFailure() async throws {
        let http = StubHTTP(), vault = MemoryVault.signedIn(expires: -1)
        let plan = PlanProvider(vault: vault, http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.enqueue(["detail": "unknown"], status: 503)
        try http.enqueue(["error": "invalid_grant"], status: 400)
        await #expect(throws: Failure.provider) { try await plan.loadModels() }
        #expect(plan.loggedIn)
        await #expect(throws: Failure.expired) { try await plan.loadModels() }
        #expect(!plan.loggedIn && vault.saved?.current?.login == nil)
        #expect(http.sent.allSatisfy { $0.url == SIWC.token })
    }

    @Test func logoutOnlineAndOffline() async throws {
        for success in [true, false] {
            let http = StubHTTP(), vault = MemoryVault.signedIn()
            let plan = PlanProvider(vault: vault, http: http)
            try plan.restore()
            if success {
                try http.discovery()
                http.replies.append(.init(status: 200, body: Data()))
            }
            let revoked = try await plan.signOut()
            #expect(revoked == success)
            #expect(!plan.loggedIn && vault.saved?.current?.login == nil)
            #expect(vault.saved?.current?.client == "issued")
            #expect(http.sent.count == 2)
        }
    }

    @Test func noUnsafeRevocation() async throws {
        let http = StubHTTP(), plan = try await ready(http)
        try http.enqueue(["issuer": SIWC.issuer, "jwks_uri": SIWC.issuer + "/.well-known/jwks.json",
                          "revocation_endpoint": "https://example.invalid/revoke"])
        #expect(try await plan.signOut() == false)
        #expect(http.sent.last?.url == SIWC.discovery)
    }

    @Test func unsafeEndpointOrAbsentModel() async throws {
        let http = StubHTTP()
        for bad in ["https://example.invalid", "http://localhost:11438", LocalProvider.origin + "@example.invalid"] {
            let provider = LocalProvider(endpoint: bad, http: http)
            await #expect(throws: Failure.unsafeEndpoint) { try await provider.stream(input) { _ in } }
        }
        #expect(http.sent.isEmpty)
        let local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try http.localCatalog(digest: "unknown")
        await #expect(throws: Failure.localMissing) { try await local.stream(input) { _ in } }
        await #expect(throws: Failure.localMissing) { try await local.stream(input) { _ in } }
        #expect(http.sent.allSatisfy { $0.url?.host == "127.0.0.1" && $0.httpBody == nil })
    }

    @Test func localCancellationAndPrivacy() async throws {
        let http = StubHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try http.localCatalog()
        try await local.check()
        try http.localCatalog()
        http.delay = .seconds(5)
        http.linesToSend = [#"{"message":{"content":"late"},"done":false}"#]
        let chat = Dialogue(local)
        chat.draft = "Конфиденциальный пример"
        let task = chat.send()
        try await Task.sleep(for: .milliseconds(30))
        chat.stop()
        await task?.value
        #expect(chat.exchanges.last?.state == .failed(.cancelled))
        #expect(http.sent.count == 3 && http.sent.allSatisfy { $0.url?.host == "127.0.0.1" })
        let remote = StubHTTP()
        chat.reset(to: try await ready(remote))
        chat.draft = "публичное"
        remote.linesToSend = [delta, #"data: {"type":"response.completed"}"#]
        await chat.send()?.value
        let sent = String(decoding: remote.sent.last!.httpBody!, as: UTF8.self)
        #expect(!sent.contains("Конфиденциальный"))
    }
}
