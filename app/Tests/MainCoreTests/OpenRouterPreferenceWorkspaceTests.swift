import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class PreferenceRouterHTTP: Transport {
    let model: String
    var requests: [URLRequest] = []
    init(model: String) { self.model = model }
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        func entry(_ id: String) -> [String: Any] {
            ["id": id, "name": id, "pricing": ["prompt": "0", "completion": "0"], "context_length": 32768]
        }
        let object: [String: Any] = request.url?.path == "/api/v1/key" ?
            ["data": ["label": "fixture"]] : ["data": [entry("openrouter/free"), entry(model)]]
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request); throw Failure.denied
    }
}

@MainActor struct OpenRouterPreferenceWorkspaceTests {
    @Test func encryptedPreferenceReopensOnlyExactSavedKeyAndProfileWithoutNetwork() async throws {
        let lab = Lab(), another = Lab()
        defer { lab.clean(); another.clean() }
        let initial = try lab.workspace(lab.server())
        let key = "fixture-router-preference-key"
        let alpha = "fixture/alpha:free", beta = "fixture/beta:free"
        let firstHTTP = PreferenceRouterHTTP(model: alpha), first = OpenRouterProvider(http: firstHTTP)
        try first.configure(key: key)
        try initial.attachOpenRouterSavedPreference(key: key, to: first, confidential: false)
        #expect(firstHTTP.requests.isEmpty && !first.capabilities.ready)
        try await first.refreshCatalog()
        try first.choose(alpha)
        #expect(try initial.rememberOpenRouterModel(from: first, confidential: false))
        let proof = try #require(first.savedPreferenceProof)
        #expect(proof.count == 32 && proof != Data(key.utf8))
        #expect(proof != (try initial.workPairOpenRouterAuthorization(key, lane: "A", confidential: false).proof))
        let sealed = try Data(contentsOf: lab.dir.appendingPathComponent("client/replica.sealed"))
        #expect(sealed.range(of: Data(key.utf8)) == nil && sealed.range(of: Data(alpha.utf8)) == nil)

        let reopened = try lab.workspace(lab.server())
        #expect(reopened.navigationIdentity != initial.navigationIdentity)
        let nextHTTP = PreferenceRouterHTTP(model: beta), next = OpenRouterProvider(http: nextHTTP)
        try next.configure(key: key)
        try reopened.attachOpenRouterSavedPreference(key: key, to: next, confidential: false)
        #expect(next.selectedModelID == alpha && next.savedPreferenceProof == proof)
        #expect(next.savedPreferenceScope == reopened.navigationIdentity && nextHTTP.requests.isEmpty && !next.capabilities.ready)
        #expect(throws: DomainError.forbidden) { try reopened.rememberOpenRouterModel(from: next, confidential: false) }
        #expect(throws: DomainError.forbidden) { try reopened.rememberOpenRouterModel(from: first, confidential: false) }
        try await next.refreshCatalog()
        #expect(next.selectedModelID == alpha && next.selectedModelUnavailable && !next.capabilities.ready)
        try next.choose(beta)
        #expect(try reopened.rememberOpenRouterModel(from: next, confidential: false))

        let other = try another.workspace(another.server()), otherHTTP = PreferenceRouterHTTP(model: beta)
        let otherProvider = OpenRouterProvider(http: otherHTTP)
        try otherProvider.configure(key: key)
        try other.attachOpenRouterSavedPreference(key: key, to: otherProvider, confidential: false)
        #expect(otherProvider.selectedModelID == "openrouter/free" && otherProvider.savedPreferenceProof != proof)
        #expect(otherHTTP.requests.isEmpty)
        let changedHTTP = PreferenceRouterHTTP(model: beta), changed = OpenRouterProvider(http: changedHTTP)
        let changedKey = "fixture-different-router-key"
        try changed.configure(key: changedKey)
        try reopened.attachOpenRouterSavedPreference(key: changedKey, to: changed, confidential: false)
        #expect(changed.needsExplicitModelSelection && changed.savedPreferenceProof != proof && changedHTTP.requests.isEmpty)
        try await changed.refreshCatalog()
        #expect(!changed.capabilities.ready && changed.selectedModelID.isEmpty)
        try changed.choose(beta)
        #expect(try reopened.rememberOpenRouterModel(from: changed, confidential: false))

        let transientHTTP = PreferenceRouterHTTP(model: alpha), transient = OpenRouterProvider(http: transientHTTP)
        try transient.configure(key: key)
        try await transient.refreshCatalog()
        try transient.choose(alpha)
        #expect(try !reopened.rememberOpenRouterModel(from: transient, confidential: false))
        let again = try lab.workspace(lab.server())
        let checkHTTP = PreferenceRouterHTTP(model: beta), check = OpenRouterProvider(http: checkHTTP)
        try check.configure(key: changedKey)
        try again.attachOpenRouterSavedPreference(key: changedKey, to: check, confidential: false)
        #expect(check.selectedModelID == beta && checkHTTP.requests.isEmpty)
        #expect(throws: DomainError.forbidden) { try again.clearOpenRouterModelPreference(confidential: true) }
        try again.clearOpenRouterModelPreference(confidential: false)
        let final = try lab.workspace(lab.server()), erased = OpenRouterProvider(http: checkHTTP)
        try erased.configure(key: changedKey)
        try final.attachOpenRouterSavedPreference(key: changedKey, to: erased, confidential: false)
        #expect(erased.selectedModelID == "openrouter/free" && !erased.capabilities.ready && checkHTTP.requests.isEmpty)
    }
}
