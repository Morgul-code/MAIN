import Foundation
import Testing
@testable import MainCore
@testable import MainApp

@MainActor private final class ReasoningClientTransport: Transport {
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        guard request.url?.path == "/v1/models" else { throw Failure.denied }
        return .init(status: 200, body: Data(#"{"models":[{"slug":"gpt-6.3-astra","display_name":"Astra","visibility":"list"},{"slug":"synthetic-unknown","display_name":"Unknown","visibility":"list"}]}"#.utf8))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        if try read(#"data: {"type":"response.output_text.delta","delta":"Синтетический ответ."}"#) { return }
        guard try read(#"data: {"type":"response.completed"}"#) else { throw Failure.interrupted }
    }
}

@MainActor private final class ReasoningClientVault: Vault {
    var saved = Accounts(registrations: [
        Registration(client: "synthetic", subject: "synthetic", login:
            Login(access: UUID().uuidString, refresh: UUID().uuidString, idToken: UUID().uuidString,
                  nonce: UUID().uuidString, expires: Date().addingTimeInterval(1800), scopes: SIWC.direct))
    ], selected: 0)
    func load() throws -> Accounts? { saved }
    func save(_ accounts: Accounts) throws { saved = accounts }
}

@MainActor struct ModelReasoningClientTests {
    @Test func realComposerSelectionReachesSelectedPlanTransportAndPreservesDraft() async throws {
        let transport = ReasoningClientTransport()
        let plan = PlanProvider(vault: ReasoningClientVault(), http: transport)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try await plan.loadModels()
        let main = Client(plan: plan)
        main.chat.reset(to: plan)
        let initial = try #require(main.currentModelDescriptor)
        let draft = "Почему свет рассеивается в атмосфере?"
        main.chat.draft = draft
        try main.chooseReasoningEffort(.medium, expected: initial)
        #expect(main.chat.draft == draft && main.chat.exchanges.isEmpty && transport.requests.count == 1)
        #expect(main.currentModelDescriptor?.reasoningEffort == .medium)
        #expect(throws: Failure.denied) { try main.chooseReasoningEffort(.high, expected: initial) }
        main.submit()
        let until = ContinuousClock.now + .seconds(4)
        while main.chat.streaming && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
        #expect(main.chat.exchanges.last?.state == .complete)
        let data = try #require(transport.requests.last?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((body["reasoning"] as? [String: String]) == ["effort": "medium"])
        #expect(transport.requests.count == 2)
        let stale = try #require(main.currentModelDescriptor)
        plan.choose(try #require(plan.models.last))
        #expect(main.currentModelDescriptor?.reasoningEfforts == [.providerDefault])
        #expect(throws: Failure.denied) { try main.chooseReasoningEffort(.high, expected: stale) }
        main.chat.reset(to: main.local)
        #expect(main.currentModelDescriptor?.reasoningEfforts == [.providerDefault])
        #expect(throws: Failure.denied) { try main.chooseReasoningEffort(.high, expected: stale) }
        #expect(transport.requests.count == 2)
    }
}
