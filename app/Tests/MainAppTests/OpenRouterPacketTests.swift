import Foundation
import MainDomain
import Testing
@testable import MainApp
@testable import MainCore

@MainActor private final class PacketCloudTransport: Transport {
    var requests: [URLRequest] = []
    var proposal = #"[{"tool":"create_task","title":"Синтетический эскиз"},{"tool":"create_task","title":"Синтетический обжиг"}]"#
    var toolName = "main_plan"
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let object: [String: Any]
        switch request.url?.path {
        case "/api/v1/key": object = ["data": ["label": "synthetic"]]
        case "/api/v1/models":
            object = ["data": [["id": "openrouter/free", "name": "Synthetic router",
                               "pricing": ["prompt": "0", "completion": "0"], "context_length": 32768,
                               "supported_parameters": ["tools", "tool_choice"]]]]
        case "/api/v1/chat/completions":
            let args = String(decoding: try JSONEncoder().encode(["plan_json": proposal]), as: UTF8.self)
            object = ["model": "openrouter/free", "choices": [[
                "index": 0, "finish_reason": "tool_calls", "message": [
                    "tool_calls": [["type": "function", "function": [
                        "name": toolName, "arguments": args]]]]
            ]], "usage": ["prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15, "cost": 0]]
        default: throw Failure.denied
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request); throw Failure.denied
    }
}
private actor PacketOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct OpenRouterPacketTests {
    private func ready(_ http: PacketCloudTransport) async throws -> OpenRouterProvider {
        let provider = OpenRouterProvider(http: http)
        try provider.configure(key: "fixture-" + UUID().uuidString)
        try await provider.refreshCatalog()
        return provider
    }
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    @Test func oneReviewedCloudGoalThenLocalPacketAndResumeNeverRefeedResults() async throws {
        let http = PacketCloudTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-cloud-packet-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: PacketOfflineServer())
        main.workspace = space; main.chat.reset(to: provider)
        var hidden = Draft("Синтетическая скрытая запись", kind: .fact)
        hidden.sensitivity = .device; hidden.localContext = true
        _ = try await space.confirm(space.propose(.init(.remember, data: hidden)))
        try space.setAgentPreferences(autoCreate: true, localContext: true)
        main.chat.draft = "Автопилот: облачный пакет: Разбей изготовление керамики на задачи"
        main.submit()
        let preview = try #require(main.agentOrderedRemotePreview)
        #expect(http.requests.count == 2 && space.records.count == 1 && main.agentChatTask == nil)
        main.cancelRemoteOrderedPacket()
        main.approveRemoteOrderedPacket(preview)
        #expect(http.requests.count == 2)
        main.submit()
        let approved = try #require(main.agentOrderedRemotePreview)
        main.approveRemoteOrderedPacket(approved)
        defer { main.agentChatTask?.cancel(); main.agentChatReview.resolve(false) }
        try await wait { main.agentChatReview.pending != nil }
        let first = try #require(main.agentChatReview.pending)
        let work = try #require(main.agentChatTask)
        #expect(http.requests.count == 3 && space.records.count == 1)
        let body = try #require(http.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.count == 2 && messages.last?["content"] == approved.goal)
        #expect(!String(decoding: body, as: UTF8.self).contains(hidden.text))
        let providerRules = try #require(json["provider"] as? [String: Any])
        let price = try #require(providerRules["max_price"] as? [String: Int])
        #expect(price["prompt"] == 0 && price["completion"] == 0 && price["request"] == 0)
        #expect(providerRules["allow_fallbacks"] as? Bool == false)
        #expect(main.chat.exchanges.last?.answer.contains("OpenRouter предложил") == true)
        main.agentChatReview.resolve(true, expected: first.key)
        try await wait { main.agentChatReview.pending != nil }
        let second = try #require(main.agentChatReview.pending)
        main.agentChatReview.resolve(false, expected: second.key)
        await work.value
        #expect(main.agentOrderedCheckpoint?.fromCloud == true && space.records.count == 2)
        main.chat.draft = "Автопилот: продолжить пакет"
        main.submit()
        let resumed = try #require(main.agentChatTask)
        defer { resumed.cancel(); main.agentChatReview.resolve(false) }
        try await wait { main.agentChatReview.pending != nil }
        let remaining = try #require(main.agentChatReview.pending)
        #expect(remaining.action == second.action)
        main.agentChatReview.resolve(true, expected: remaining.key)
        await resumed.value
        #expect(http.requests.count == 3 && provider.usage.requests == 1 && provider.usage.totalTokens == 15)
        #expect(space.records.count == 3 && main.agentOrderedCheckpoint == nil)
        #expect(main.chat.exchanges.last?.answer.contains("OpenRouter получил только отдельно подтверждённую цель") == true)
        let budget = space.modelBudgetState.ledger.totals(contour: .personal, at: Date(), monthly: true)
        #expect(budget.requests == 1 && budget.knownInputTokens == 10 && budget.knownOutputTokens == 5)
    }

    @Test func malformedCloudPlanAndStalePreviewNeverWriteOrRetry() async throws {
        let http = PacketCloudTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-cloud-packet-invalid-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: PacketOfflineServer())
        main.workspace = space; main.chat.reset(to: provider)
        main.chat.draft = "Автопилот: облачный пакет: Разбей изготовление керамики на задачи"
        main.submit()
        let stale = try #require(main.agentOrderedRemotePreview)
        var changed = Draft("Синтетическая новая задача", kind: .task); changed.sensitivity = .device
        _ = try await space.confirm(space.propose(.init(.createTask, data: changed)))
        main.approveRemoteOrderedPacket(stale)
        #expect(http.requests.count == 2 && main.agentChatTask == nil)
        main.submit()
        let approved = try #require(main.agentOrderedRemotePreview)
        http.proposal = #"[{"tool":"create_task","title":"Синтетический эскиз"},{"tool":"read_memory","query":"запись"}]"#
        main.approveRemoteOrderedPacket(approved)
        let work = try #require(main.agentChatTask)
        await work.value
        #expect(http.requests.count == 3 && provider.usage.requests == 1 && space.records.count == 1)
        #expect(main.agentChatReview.pending == nil && main.agentOrderedCheckpoint == nil)
        #expect(main.chat.exchanges.last?.answer.contains("автоматического повтора нет") == true)
    }
}
