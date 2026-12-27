import Foundation
import MainDomain
import Testing
@testable import MainApp
@testable import MainCore

@MainActor private final class HandoffAppTransport: Transport {
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let object: [String: Any]
        switch request.url?.path {
        case "/api/v1/key": object = ["data": ["label": "synthetic"]]
        case "/api/v1/models":
            object = ["data": [["id": "openrouter/free", "name": "Synthetic free router",
                               "pricing": ["prompt": "0", "completion": "0"], "context_length": 32768,
                               "supported_parameters": []]]]
        default: throw Failure.denied
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        for line in [
            #"data: {"model":"openrouter/free","choices":[{"index":0,"delta":{"content":"Синтетический ответ."}}]}"#,
            #"data: {"model":"openrouter/free","choices":[{"index":0,"finish_reason":"stop","delta":{}}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":4,"completion_tokens":2,"total_tokens":6,"cost":0}}"#,
            "data: [DONE]"
        ] { if try read(line) { return } }
    }
}
private actor HandoffAppOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct ReviewedContextAppTests {
    @Test func explicitManualHandoffStagesWithoutRequestsThenSendsExactTextOnly() async throws {
        let http = HandoffAppTransport(), provider = OpenRouterProvider(http: http)
        try provider.configure(key: "fixture-" + UUID().uuidString)
        try await provider.refreshCatalog()
        let main = Client(openRouter: provider)
        let dir = URL.temporaryDirectory.appendingPathComponent("main-handoff-fixture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let space = try Workspace(directory: dir, keys: ProfileKeys(), server: HandoffAppOfflineServer())
        main.workspace = space
        var secret = Draft("Синтетический закрытый факт проекта")
        secret.sensitivity = .device
        _ = try await space.confirm(space.propose(.init(.remember, data: secret)))
        main.chat.reset(to: provider)
        let scope = try #require(main.chat.reviewedContextScope(profile: space.navigationIdentity))
        #expect(space.reviewedContextCandidates(scope: scope, query: "факт проекта", confidential: false).isEmpty)
        let preview = try space.prepareReviewedContext(scope: scope, query: "", selected: [],
            summary: "Мне удобны краткие объяснения.", question: "Как изучать массивы?", confidential: false)
        try main.chat.stageReviewedContext(preview, ownerConfirmed: true) {
            guard let actual = main.chat.reviewedContextScope(profile: space.navigationIdentity) else { return false }
            return space.validatesReviewedContext(preview, scope: actual, confidential: false)
        }
        #expect(http.requests.count == 2 && main.chat.exchanges.isEmpty && main.chat.draft == preview.payload)
        main.submit()
        let deadline = ContinuousClock.now + .seconds(3)
        while main.chat.streaming && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(main.chat.exchanges.last?.state == .complete)
        #expect(http.requests.count == 3)
        let body = try #require(http.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.last?["content"] == preview.payload)
        #expect(!String(decoding: body, as: UTF8.self).contains(secret.text))
    }
}
