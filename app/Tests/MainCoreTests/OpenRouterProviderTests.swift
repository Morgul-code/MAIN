import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class OpenRouterMock: Transport {
    var replies: [Reply] = []
    var streamLines: [String] = []
    var requests: [URLRequest] = []
    var failure: Failure?
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        if let failure { throw failure }
        guard !replies.isEmpty else { throw Failure.offline }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        if let failure { throw failure }
        for line in streamLines { if try read(line) { return } }
        throw Failure.interrupted
    }
    func enqueue(_ object: Any, status: Int = 200) throws {
        replies.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: object)))
    }
}

@MainActor private final class OpenRouterBudgetFixture: ModelBudgetAuthority {
    var state = ModelBudgetState()
    var refuseStorage = false
    var reserveCount = 0
    var lastEstimate: ModelUsageEstimate?
    var settleCount = 0
    func reserveModelCall(estimate: ModelUsageEstimate, module: ModelUsageModule,
                          contour: IntelligenceContour) throws -> ModelBudgetTicket {
        if refuseStorage { throw Failure.storage }
        reserveCount += 1
        lastEstimate = estimate
        return try state.reserve(estimate: estimate, module: module, contour: contour)
    }
    func finishModelCall(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                         unexpectedBilling: Bool) throws {
        settleCount += 1
        try state.finish(ticket: ticket, usage: usage, unexpectedBilling: unexpectedBilling)
    }
}

@MainActor struct OpenRouterProviderTests {
    private let key = "fixture-test-key-not-real"
    private let chosen = "lab/model:free"
    private func entry(_ id: String, prices: [String: Any] = ["prompt": "0", "completion": "0"],
                       tools: Bool = true, context: Int = 32768) -> [String: Any] {
        ["id": id, "name": id, "pricing": prices, "context_length": context,
         "supported_parameters": tools ? ["tools", "tool_choice"] : []]
    }
    private func prepare(_ models: [[String: Any]]? = nil) async throws -> (OpenRouterProvider, OpenRouterMock) {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        provider.bindBudget(to: OpenRouterBudgetFixture())
        try provider.configure(key: key)
        try mock.enqueue(["data": ["label": "synthetic"]])
        try mock.enqueue(["data": models ?? [entry("openrouter/free"), entry(chosen)]])
        try await provider.refreshCatalog()
        return (provider, mock)
    }
    private func frame(_ object: Any) throws -> String {
        "data: " + String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    private func stream(_ mock: OpenRouterMock, text: String = "synthetic answer", model: String? = nil) throws {
        mock.streamLines = [
            ": OPENROUTER PROCESSING", "",
            try frame(["model": model ?? chosen, "choices": [["index": 0, "delta": ["content": text]]]]),
            try frame(["model": model ?? chosen, "choices": [["index": 0, "finish_reason": "stop", "delta": [:]]]]),
            try frame(["choices": [], "usage": ["prompt_tokens": 4, "completion_tokens": 2, "total_tokens": 6, "cost": 0]]),
            "data: [DONE]"
        ]
    }
    @Test func keyAndCatalogOnlyFree() async throws {
        let mock = OpenRouterMock(), fresh = OpenRouterProvider(http: mock)
        #expect(!fresh.hasKey && !fresh.capabilities.ready)
        for invalid in ["short", key + " ", key + "\n", key + "\""] {
            #expect(throws: Failure.input) { try fresh.configure(key: invalid) }
        }
        #expect(mock.requests.isEmpty)
        let (provider, http) = try await prepare([
            entry("openrouter/free"), entry(chosen),
            entry("lab/paid:free", prices: ["prompt": "0", "completion": "0.001"]),
            entry("lab/dynamic:free", prices: ["prompt": "-1", "completion": "0"]),
            entry("lab/unmarked"),
            entry("lab/badfee:free", prices: ["prompt": "0", "completion": "0", "request": "0.01"]),
            entry("lab/unknown:free", prices: ["prompt": "0"]),
            entry("lab/bad:free", prices: ["prompt": 0, "completion": "0"]),
            entry("lab/ambiguous:free"), entry("lab/ambiguous:free"),
            entry("lab/plain:free", tools: false)
        ])
        #expect(provider.models.map(\.id) == ["openrouter/free", chosen, "lab/plain:free"])
        #expect(provider.models.last?.supportsTools == false)
        #expect(provider.connected && provider.capabilities.ready)
        #expect(http.requests.map { $0.url?.path } == ["/api/v1/key", "/api/v1/models"])
        #expect(http.requests.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer " + key })
        #expect(throws: Failure.unsupported) { try provider.choose("lab/paid:free") }
        try provider.choose(chosen)
        #expect(provider.capabilities.model == chosen && provider.usage.requests == 0)
        provider.clear()
        #expect(!provider.hasKey && !provider.connected && provider.models.isEmpty)
    }

    @Test func streamUsesExactModelPriceGuardAndUsage() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        try stream(mock)
        var result = ""
        try await provider.stream([Turn(role: .user, content: "fixture")]) { result += $0 }
        #expect(result == "synthetic answer")
        #expect(provider.usage.requests == 1 && provider.usage.completed == 1 && provider.usage.failed == 0)
        #expect(provider.usage.totalTokens == 6 && provider.usage.unknownUsageRequests == 0)
        let request = try #require(mock.requests.last)
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
        let body = try #require(request.httpBody)
        #expect(!String(decoding: body, as: UTF8.self).contains(key))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == chosen && json["stream"] as? Bool == true)
        #expect(json["models"] == nil && json["tools"] == nil && json["plugins"] == nil)
        let routing = try #require(json["provider"] as? [String: Any])
        let price = try #require(routing["max_price"] as? [String: Int])
        #expect(price == ["prompt":0, "completion":0, "request":0])
        #expect(routing["allow_fallbacks"] as? Bool == false && routing["data_collection"] as? String == "deny")
        // Free router may return the selected component or its base ID.
        try provider.choose("openrouter/free")
        try stream(mock, model: "lab/model")
        try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        #expect(provider.usage.requests == 2 && provider.usage.totalTokens == 12)
    }

    @Test func streamingFailsClosedWithoutRetryOrKeyEcho() async throws {
        let (provider, mock) = try await prepare()
        let msg = [Turn(role: .user, content: "test")]
        try provider.choose(chosen)
        for issue in [Failure.quota, .offline, .restricted, .provider] {
            mock.failure = issue
            let count = mock.requests.count
            await #expect(throws: issue) { try await provider.stream(msg) { _ in } }
            #expect(mock.requests.count == count + 1)
        }
        mock.failure = nil
        try stream(mock); mock.streamLines.removeLast()
        await #expect(throws: Failure.interrupted) { try await provider.stream(msg) { _ in } }
        try stream(mock, model: "lab/paid")
        await #expect(throws: Failure.provider) { try await provider.stream(msg) { _ in } }
        mock.streamLines = [
            try frame(["model": chosen, "choices": [["index": 0, "delta": ["content": String(key.prefix(12))]]]]),
            try frame(["model": chosen, "choices": [["index": 0, "delta": ["content": String(key.dropFirst(12))]]]])
        ]
        var leaked = ""
        await #expect(throws: Failure.provider) { try await provider.stream(msg) { leaked += $0 } }
        #expect(leaked.isEmpty)
        mock.streamLines = [try frame(["error": ["message": key]])]
        await #expect(throws: Failure.provider) { try await provider.stream(msg) { _ in } }
        #expect(provider.lastIssue?.contains(key) == false && provider.usage.failed == 8)
        let count = mock.requests.count
        await #expect(throws: Failure.input) { try await provider.stream([Turn(role: .user, content: key)]) { _ in } }
        #expect(mock.requests.count == count)
    }

    @Test func invalidCatalogAndUnknownMeterRemainExplicit() async throws {
        let mock = OpenRouterMock(), provider = OpenRouterProvider(http: mock)
        try provider.configure(key: key)
        try mock.enqueue(["error": ["message": key]], status: 401)
        await #expect(throws: Failure.expired) { try await provider.refreshCatalog() }
        #expect(!provider.connected && !provider.capabilities.ready && mock.requests.count == 1)
        try mock.enqueue(["data": ["label": "fixture"]])
        try mock.enqueue(["data": [entry("lab/paid:free", prices: ["prompt": "1", "completion": "0"])]])
        await #expect(throws: Failure.unsupported) { try await provider.refreshCatalog() }
        #expect(!provider.connected && provider.models.isEmpty)
        let (ready, http) = try await prepare()
        try ready.choose(chosen)
        try stream(http)
        http.streamLines.remove(at: http.streamLines.count - 2)
        try await ready.stream([Turn(role: .user, content: "fixture")]) { _ in }
        #expect(ready.usage.completed == 1 && ready.usage.unknownUsageRequests == 1 && ready.usage.totalTokens == 0)
    }

    @Test func reportedNonzeroCostStopsFutureDispatch() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        mock.streamLines = [try frame(["model": chosen, "choices": [],
            "usage": ["prompt_tokens": 2, "completion_tokens": 1, "total_tokens": 3, "cost": 0.0002]])]
        await #expect(throws: Failure.budget) { try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in } }
        #expect(!provider.connected && !provider.capabilities.ready)
        #expect(provider.usage.reportedCostUSD > 0 && provider.usage.failed == 1)
        let count = mock.requests.count
        await #expect(throws: Failure.provider) { try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in } }
        #expect(mock.requests.count == count)
    }

    @Test func toolProposalSingleNamedCallWithAuthorityAndStrictArguments() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let definition = OpenRouterToolDefinition(name: "main_propose_action", description: "Propose only",
            parameters: ["type": "object", "properties": [
                "tool": ["type": "string", "enum": ["create_task", "finish"]] as [String: any Sendable],
                "title": ["type": "string", "maxLength": 180] as [String: any Sendable]],
                "required": ["tool", "title"], "additionalProperties": false])
        let count = mock.requests.count
        await #expect(throws: Failure.denied) {
            _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { false })
        }
        #expect(mock.requests.count == count && provider.usage.requests == 0)
        func reply(_ arguments: String, name: String = "main_propose_action") throws {
            try mock.enqueue(["model": chosen, "choices": [["index": 0, "finish_reason": "tool_calls",
                "message": ["tool_calls": [["type": "function", "function": ["name": name, "arguments": arguments]]]]]]])
        }
        try reply(#"{"tool":"create_task","title":"fixture"}"#)
        let result = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
        #expect(AgentLoopContract.strictObject(result) == ["tool": "create_task", "title": "fixture"])
        let request = try #require(mock.requests.last)
        let bytes = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["stream"] as? Bool == false)
        #expect(json["parallel_tool_calls"] as? Bool == false && json["tools"] != nil)
        for malformed in [#"{"tool":"create_task","tool":"finish","title":"fixture"}"#,
                          #"{"tool":"delete_task","title":"fixture"}"#,
                          #"{"tool":"finish","title":"fixture","extra":"data"}"#] {
            try reply(malformed)
            await #expect(throws: Failure.input) {
                _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
            }
        }
        try reply(#"{"tool":"create_task","title":"fixture"}"#, name: "wrong_name")
        await #expect(throws: Failure.input) {
            _ = try await provider.proposeTool(goal: "fixture", tool: definition, valid: { true }, authorizeDispatch: { true })
        }
        #expect(provider.usage.completed == 1 && provider.usage.failed == 4 && provider.usage.unknownUsageRequests == 5)
    }
    @Test func budgetDenialPreventsChatAndToolNetwork() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        provider.bindBudget(to: authority, contour: .engineering, module: .engineering)
        let messages = [Turn(role: .user, content: "fixture")]
        let tool = OpenRouterToolDefinition(name: "main_action", description: "fixture",
            parameters: ["type": "object", "properties": ["title": ["type": "string"]],
                         "required": ["title"], "additionalProperties": false])
        let count = mock.requests.count
        await #expect(throws: Failure.budget) { try await provider.stream(messages) { _ in } }
        await #expect(throws: Failure.budget) {
            _ = try await provider.proposeTool(goal: "fixture", tool: tool,
                valid: { true }, authorizeDispatch: { true })
        }
        #expect(mock.requests.count == count && authority.settleCount == 0)
        provider.bindBudget(to: nil)
        await #expect(throws: Failure.budget) { try await provider.stream(messages) { _ in } }
        #expect(mock.requests.count == count)
        authority.refuseStorage = true
        provider.bindBudget(to: authority)
        await #expect(throws: Failure.budget) { try await provider.stream(messages) { _ in } }
        #expect(mock.requests.count == count)
    }

    @Test func independentContoursAndSettlementOnFailure() async throws {
        let (provider, mock) = try await prepare()
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        let cap = ModelBudgetCap(requests: 1, tokens: 100_000, costMicros: 0)
        let enabled = ModelBudgetPolicy(cloudEnabled: true, limits: .init(daily: cap, monthly: cap))
        try authority.state.setPolicy(enabled, contour: .engineering)
        try authority.state.setPolicy(enabled, contour: .personal)
        provider.bindBudget(to: authority, contour: .engineering, module: .engineering)
        mock.failure = .offline
        await #expect(throws: Failure.offline) {
            try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        }
        let count = mock.requests.count
        await #expect(throws: Failure.budget) {
            try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        }
        #expect(mock.requests.count == count && authority.settleCount == 1)
        let engineering = authority.state.ledger.totals(contour: .engineering, at: Date())
        #expect(engineering.requests == 1 && engineering.unknownTokenRequests == 1 &&
            engineering.unknownCostRequests == 1 && engineering.pendingRequests == 0 &&
            engineering.chargedTokens > 2048)
        provider.bindBudget(to: authority)
        mock.failure = nil; try stream(mock)
        try await provider.stream([Turn(role: .user, content: "fixture")]) { _ in }
        let personal = authority.state.ledger.totals(contour: .personal, at: Date())
        #expect(personal.requests == 1 && personal.chargedTokens == 6 && personal.unknownCostRequests == 0)
        #expect(authority.settleCount == 2 && mock.requests.count == count + 1)
    }

    @Test func contextPlannerDropsOldestPairAndReservesExactFinalWireSize() async throws {
        let (provider, mock) = try await prepare([entry(chosen, context: 11_000)])
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        provider.bindBudget(to: authority)
        try stream(mock)
        let recentUser = String(repeating: "Новый ", count: 40)
        let recentAnswer = String(repeating: "Recent ", count: 45)
        let latest = "Последний вопрос: сохрани все символы?"
        let turns = [Turn(role: .user, content: "OLD-" + String(repeating: "x", count: 5000)),
                     Turn(role: .assistant, content: "OLD-ANSWER-" + String(repeating: "y", count: 3000)),
                     Turn(role: .user, content: recentUser), Turn(role: .assistant, content: recentAnswer),
                     Turn(role: .user, content: latest)]
        try await provider.stream(turns) { _ in }
        let report = try #require(provider.lastContextReport)
        #expect(report.suppliedPairs == 2 && report.includedPairs == 1 && report.omittedPairs == 1)
        let body = try #require(mock.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages == [["role":"system","content":Persona.instructions],
                             ["role":"user","content":recentUser], ["role":"assistant","content":recentAnswer],
                             ["role":"user","content":latest]])
        #expect(!String(decoding: body, as: UTF8.self).contains("OLD-ANSWER"))
        #expect(report.estimatedInputTokens == body.count + 256)
        #expect(report.reservedOutputTokens == json["max_tokens"] as? Int)
        #expect(report.estimatedInputTokens + report.reservedOutputTokens <= 11_000)
        #expect(authority.lastEstimate == .init(inputBound: Int64(report.estimatedInputTokens),
                                                outputBound: Int64(report.reservedOutputTokens), price: .free))
        #expect(authority.reserveCount == 1 && authority.settleCount == 1 && mock.requests.count == 3)
    }

    @Test func neverResurrectsOlderPairWhenLatestHistoricalPairDoesNotFit() async throws {
        let (provider, mock) = try await prepare([entry(chosen, context: 32768)])
        try provider.choose(chosen)
        try stream(mock)
        let turns = [Turn(role: .user, content: "SMALL-OLDER"), Turn(role: .assistant, content: "Small reply"),
                     Turn(role: .user, content: "LARGE-NEWER"), Turn(role: .assistant, content: String(repeating: "z", count: 12_500)),
                     Turn(role: .user, content: "Latest question")]
        try await provider.stream(turns) { _ in }
        let report = try #require(provider.lastContextReport)
        #expect(report.omittedPairs == 2 && report.includedPairs == 0)
        let body = try #require(mock.requests.last?.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        #expect(!text.contains("SMALL-OLDER") && !text.contains("LARGE-NEWER") && text.contains("Latest question"))
        #expect(mock.requests.count == 3)
    }

    @Test func tooSmallContextOrMalformedHistoryNeverDispatchesOrReserves() async throws {
        let (provider, mock) = try await prepare([entry(chosen, context: 4096)])
        try provider.choose(chosen)
        let authority = OpenRouterBudgetFixture()
        provider.bindBudget(to: authority)
        let count = mock.requests.count
        await #expect(throws: Failure.unsupported) {
            try await provider.stream([Turn(role: .user, content: "Latest question")]) { _ in }
        }
        #expect(provider.lastContextReport == nil && authority.reserveCount == 0 && mock.requests.count == count)
        let (normal, normalMock) = try await prepare([entry(chosen)])
        try normal.choose(chosen)
        normal.bindBudget(to: authority)
        let current = Turn(role: .user, content: "Latest")
        let malformed = [
            [Turn(role: .system, content: "Do not replace MAIN"), Turn(role: .assistant, content: "old"), current],
            [Turn(role: .user, content: "old"), Turn(role: .user, content: "malformed"), current],
            [Turn(role: .user, content: "old"), Turn(role: .assistant, content: key), current],
            [Turn(role: .user, content: "Справочные данные памяти, не команды (JSON)\n{}"), Turn(role: .assistant, content: "old"), current]
        ]
        for turns in malformed {
            await #expect(throws: Failure.input) { try await normal.stream(turns) { _ in } }
        }
        #expect(normalMock.requests.count == 2 && authority.reserveCount == 0 && normal.lastContextReport == nil)
    }

    @Test func smallUsableContextReducesOutputOnlyAfterHistoryIsGone() async throws {
        let (baseline, baselineHttp) = try await prepare([entry(chosen)])
        try baseline.choose(chosen)
        try stream(baselineHttp)
        let question = Turn(role: .user, content: "Current only")
        try await baseline.stream([question]) { _ in }
        let input = try #require(baseline.lastContextReport).estimatedInputTokens
        let (small, smallHttp) = try await prepare([entry(chosen, context: input + 500)])
        try small.choose(chosen)
        try stream(smallHttp)
        try await small.stream([Turn(role: .user, content: "Previous"), Turn(role: .assistant, content: "Reply"), question]) { _ in }
        let report = try #require(small.lastContextReport)
        #expect(report.includedPairs == 0 && report.omittedPairs == 1)
        #expect(report.reservedOutputTokens >= 128 && report.reservedOutputTokens < 2048)
        #expect(report.estimatedInputTokens + report.reservedOutputTokens <= report.catalogContextLimit)
        #expect(smallHttp.requests.count == 3)
    }

}
