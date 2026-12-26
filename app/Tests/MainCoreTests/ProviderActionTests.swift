import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ProviderActionTests {
    private let output = #"{"action":"create_task","title":"проверить чертёж","date":"завтра","replacement":"","duration":""}"#

    @Test func localAndPlanProviderUseSameTypedContract() async throws {
        let request = try #require(ActionRequest.classify("Слушай добавим в список дел проверить чертёж завтра"))
        let localHTTP = StubHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: localHTTP)
        try localHTTP.localCatalog()
        try localHTTP.enqueue(["done": true, "done_reason": "stop", "message": ["content": output]])
        let localAnswer = try await local.proposeAction(request)
        #expect(localAnswer == output && localHTTP.sent.count == 2)
        let localBody = try #require(localHTTP.sent.last?.httpBody)
        let localJSON = try #require(JSONSerialization.jsonObject(with: localBody) as? [String: Any])
        #expect(localJSON["format"] != nil && localJSON["stream"] as? Bool == false)
        #expect((localJSON["messages"] as? [[String: String]])?.map { $0["content"] } == [request.instructions, request.source])

        let planHTTP = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: planHTTP)
        try plan.restore()
        await #expect(throws: Failure.budget) { try await plan.proposeAction(request) }
        #expect(planHTTP.sent.isEmpty)
        plan.allowIncludedUsage(true)
        try planHTTP.catalog()
        try await plan.loadModels()
        let delta = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": output])
        planHTTP.linesToSend = ["data: " + String(decoding: delta, as: UTF8.self), #"data: {"type":"response.completed"}"#]
        #expect(try await plan.proposeAction(request) == output)
        let planBody = try #require(planHTTP.sent.last?.httpBody)
        let planJSON = try #require(JSONSerialization.jsonObject(with: planBody) as? [String: Any])
        #expect(planHTTP.sent.count == 2 && planJSON["store"] as? Bool == false)
        #expect(planJSON["instructions"] as? String == request.instructions)
        #expect((planJSON["input"] as? [[String: String]]) == [["role": "user", "content": request.source]])
    }

    @Test func chatGPTAgentPlanningIsExplicitAndSingleTurnOnly() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        let goal = "Подготовить вымышленный проект"
        await #expect(throws: Failure.denied) { _ = try await plan.proposeAgentMission(goal, confirmedNonPersonal: false) }
        await #expect(throws: Failure.budget) { _ = try await plan.proposeAgentMission(goal, confirmedNonPersonal: true) }
        #expect(http.sent.isEmpty)
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let output = #"[{"tool":"create_task","title":"Описать интерфейс"}]"#
        let delta = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": output])
        http.linesToSend = ["data: " + String(decoding: delta, as: UTF8.self), #"data: {"type":"response.completed"}"#]
        let reply = try await plan.proposeAgentMission(goal, confirmedNonPersonal: true)
        #expect(reply == output)
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["store"] as? Bool == false)
        #expect((json["input"] as? [[String: String]]) == [["role": "user", "content": goal]])
    }

    @Test func explicitLocalDisplaySourcesRevokedAcrossModes() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        var fact = Draft("Проверочный проект Альфа")
        fact.sensitivity = .device
        _ = try await ws.confirm(ws.propose(.init(.remember, data: fact)))
        let reply = ws.localDisplayMemory(.recall("Что ты помнишь о проекте Альфа?"), mode: .gemini, confidential: false)
        let source = try #require(reply.sources.first)
        #expect(ws.recordForSource(source, mode: .gemini, audience: nil)?.current?.text == fact.text)
        #expect(ws.recordForSource(source, mode: .cloud, audience: nil)?.current?.text == fact.text)
        #expect(ws.localDisplayMemory(.browse("проект Альфа"), mode: .demo, confidential: false).sources.isEmpty)
        var grants = Grants()
        grants.memory = false
        try ws.allow(grants)
        #expect(ws.recordForSource(source, mode: .gemini, audience: nil) == nil)
        #expect(ws.localDisplayMemory(.browse("проект Альфа"), mode: .gemini, confidential: false).sources.isEmpty)
        try ws.allow(Grants())
        #expect(ws.recordForSource(source, mode: .gemini, audience: nil) == nil)
        #expect(ws.localDisplayMemory(.browse("проект Альфа"), mode: .gemini, confidential: false).sources.count == 1)
    }
}
