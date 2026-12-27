import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class LocalModelHTTP: Transport {
    var replies: [Reply] = []
    var sent: [URLRequest] = []
    var linesResponse = [#"{"message":{"content":"OK"},"done":false}"#, #"{"done":true,"done_reason":"stop"}"#]
    func enqueue(_ object: Any) throws {
        replies.append(.init(status: 200, body: try JSONSerialization.data(withJSONObject: object)))
    }
    func catalog(_ rows: [(String, String)]) throws {
        try enqueue(["models": rows.map { ["name": $0.0, "digest": $0.1] }])
    }
    func fetch(_ request: URLRequest) async throws -> Reply {
        sent.append(request)
        guard !replies.isEmpty else { throw Failure.localMissing }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        sent.append(request)
        for line in linesResponse { if try read(line) { return } }
        throw Failure.interrupted
    }
}

@MainActor struct LocalModelSelectionTests {
    @Test(arguments: LocalProvider.Model.allCases)
    func exactPinnedModelReceivesOnlyLoopbackRequest(_ model: LocalProvider.Model) async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        local.choose(model)
        try http.catalog([(model.rawValue, model.digest)])
        var answer = ""
        try await local.stream([.init(role: .user, content: "Проверочный текст")]) { answer += $0 }
        #expect(answer == "OK" && local.installed == [model] && local.capabilities.ready)
        #expect(http.sent.count == 2 && http.sent.allSatisfy { $0.url?.host == "127.0.0.1" })
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == model.rawValue && json["think"] as? Bool == false)
        let messages = try #require(json["messages"] as? [[String: String]])
        let system = try #require(messages.first?["content"])
        #expect(messages.first?["role"] == "system" && system.hasPrefix(Persona.baselineInstructions))
        #expect(system.contains("Снимок даты устройства при подготовке запроса:") && system.contains("не проверка времени в интернете"))
    }

    @Test func usageTelemetryIgnoresCatalogChecksAndUsesFinalChunkAndStructuredCounts() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        let model = LocalProvider.Model.compact
        try http.catalog([(model.rawValue, model.digest)]); try await local.check()
        #expect(local.telemetry.summaries.isEmpty)
        try http.catalog([(model.rawValue, model.digest)])
        http.linesResponse = [#"{"message":{"content":"OK"},"done":false}"#,
                              #"{"done":true,"done_reason":"stop","prompt_eval_count":100,"eval_count":3}"#]
        try await local.stream([.init(role: .user, content: "Синтетический вопрос")]) { _ in }
        try http.catalog([(model.rawValue, model.digest)])
        try http.enqueue(["done": true, "done_reason": "stop", "message": ["content": "synthetic"],
                          "prompt_eval_count": 20, "eval_count": 4])
        let action = try #require(ActionRequest.classify("Добавь задачу проверить чертёж завтра"))
        _ = try await local.proposeAction(action)
        let chat = try #require(local.telemetry.summaries.first { $0.module == .chat })
        let planning = try #require(local.telemetry.summaries.first { $0.module == .planning })
        #expect(chat.totals.totalTokens == 103 && chat.totals.completed == 1 && chat.totals.unknownCost == 0)
        #expect(planning.totals.totalTokens == 24 && planning.totals.attempted == 1)
        #expect(http.sent.count == 5)
    }

    @Test func missingOrChangedModelNeverFallsBack() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        local.choose(.balanced)
        try http.catalog([(LocalProvider.Model.compact.rawValue, LocalProvider.Model.compact.digest),
                          (LocalProvider.Model.balanced.rawValue, "changed")])
        await #expect(throws: Failure.localMissing) { try await local.stream([.init(role: .user, content: "Проверка")]) { _ in } }
        #expect(local.installed == [.compact] && local.model == .balanced)
        #expect(http.sent.count == 1 && http.sent[0].httpBody == nil)
    }

    @Test func structuredActionsUseExactSelectedModel() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        let model = LocalProvider.Model.large
        local.choose(model)
        try http.catalog([(model.rawValue, model.digest)])
        try http.enqueue(["done": true, "done_reason": "stop", "message": ["content": "synthetic"]])
        let action = try #require(ActionRequest.classify("Добавь задачу проверить чертёж завтра"))
        #expect(try await local.proposeAction(action) == "synthetic")
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == model.rawValue && json["format"] != nil && json["stream"] as? Bool == false)
    }
    @Test func missionProposerUsesOnlyPinnedLoopbackGoalAndBoundedTitleSchema() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        let model = LocalProvider.Model.balanced
        local.choose(model)
        try http.catalog([(model.rawValue, model.digest)])
        let output = #"["Выбрать тему","Составить план"]"#
        try http.enqueue(["done": true, "done_reason": "stop", "message": ["content": output]])
        let goal = "Подготовить синтетический проект"
        let reply = try await local.proposeAgentMission(goal)
        #expect(reply == output)
        #expect(http.sent.count == 2 && http.sent.allSatisfy { $0.url?.host == "127.0.0.1" })
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        let schema = try #require(json["format"] as? [String: Any])
        #expect(messages.count == 2 && messages.last?["content"] == goal)
        #expect(schema["type"] as? String == "array" && schema["maxItems"] as? Int == 7)
        await #expect(throws: Failure.denied) { try await local.proposeAgentMission("token: fixture_value_12345") }
        #expect(http.sent.count == 2)
    }

    @Test func missionContextIsDataAndRevocationBeforeInferenceStopsRequest() async throws {
        let goal = "Подготовить синтетический проект"
        let lines = ["Задача: проверить синтетическую схему"]
        let encoded = try #require(AgentMissionModelContract.input(goal: goal, context: lines))
        let object = try #require(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        #expect(object["goal"] as? String == goal && object["permittedLocalFacts"] as? [String] == lines)
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try http.catalog([(LocalProvider.Model.compact.rawValue, LocalProvider.Model.compact.digest)])
        var validations = 0
        await #expect(throws: Failure.denied) {
            _ = try await local.proposeAgentMission(goal, context: lines) {
                validations += 1
                return validations == 1
            }
        }
        #expect(http.sent.count == 1 && http.sent.first?.httpBody == nil)
    }

    @Test func oneUseDispatchGateIsConsumedBeforeLocalInference() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        let model = LocalProvider.Model.compact
        try http.catalog([(model.rawValue, model.digest)])
        var dispatches = 0
        await #expect(throws: Failure.denied) {
            _ = try await local.proposeAgentMission("Синтетическая цель", context: ["Задача: синтетический факт"], valid: { true }, authorizeDispatch: {
                dispatches += 1
                return false
            })
        }
        #expect(dispatches == 1 && http.sent.count == 1 && http.sent.first?.httpBody == nil)
    }

}
