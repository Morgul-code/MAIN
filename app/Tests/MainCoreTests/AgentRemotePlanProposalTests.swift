import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct AgentRemotePlanProposalTests {
    @Test func planUsesActualSelectedModelAndNoHistoryOrLocalData() async throws {
        let http = StubHTTP(), p = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try p.restore()
        let r = try AgentLoopRequest(scope: UUID(), goal: "Создай задачу для синтетического макета",
             route: .remoteProposalOnly, tools: [.createTask, .readTasks], remoteGoalReviewed: true)
        #expect(throws: Failure.budget) { _ = try p.prepareAgentLoop(r) }
        #expect(http.sent.isEmpty)
        p.allowIncludedUsage(true)
        try http.catalog(); try await p.loadModels()
        let proposal = try p.prepareAgentLoop(r)
        let output = #"{"tool":"create_task","title":"Описать макет"}"#
        let delta = try JSONSerialization.data(withJSONObject: ["type":"response.output_text.delta","delta":output])
        http.linesToSend = ["data: " + String(decoding:delta, as:UTF8.self), #"data: {"type":"response.completed"}"#]
        let result = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(result, request: r) == .createTask(title: "Описать макет"))
        let data = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with:data) as? [String: Any])
        #expect(http.sent.count == 2 && json["model"] as? String == p.selectedModel?.slug && json["store"] as? Bool == false)
        let payload = try proposal.payload()
        #expect((json["input"] as? [[String:String]]) == [["role":"user","content":payload]])
        #expect(!String(decoding:data,as:UTF8.self).contains(r.scope.uuidString))
        let text = try #require(json["text"] as? [String:Any])
        let format = try #require(text["format"] as? [String:Any])
        #expect(format["strict"] as? Bool == true && format["schema"] != nil)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 2)
    }

    @Test func usageTelemetryRecordsOnlyReportedCountsAndNoChargeAssumption() async throws {
        let http = StubHTTP(), p = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try p.restore(); p.allowIncludedUsage(true); try http.catalog(); try await p.loadModels()
        #expect(p.telemetry.summaries.isEmpty)
        http.linesToSend = [
            #"data: {"type":"response.output_text.delta","delta":"OK"}"#,
            #"data: {"type":"response.completed","response":{"usage":{"input_tokens":21,"output_tokens":5,"total_tokens":26,"output_tokens_details":{"reasoning_tokens":2}}}}"#
        ]
        try await p.stream([.init(role: .user, content: "Синтетический текст")]) { _ in }
        http.linesToSend = [#"data: {"type":"response.incomplete"}"#]
        await #expect(throws: Failure.interrupted) { try await p.stream([.init(role: .user, content: "Синтетический текст")]) { _ in } }
        let row = try #require(p.telemetry.summaries.first)
        #expect(row.module == .chat && row.totals.attempted == 2 && row.totals.failed == 1 && row.totals.completed == 1)
        #expect(row.totals.inputTokens == 21 && row.totals.outputTokens == 5 && row.totals.totalTokens == 26 &&
            row.totals.reasoningTokens == 2 && row.totals.unknownTotal == 1 && row.totals.unknownCost == 2)
        #expect(http.sent.count == 3)
    }

    @Test func planCompletionUsesSameExactTitleAndDoesNotReturnDifferentTarget() async throws {
        let http = StubHTTP(), p = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try p.restore(); p.allowIncludedUsage(true)
        try http.catalog(); try await p.loadModels()
        let r = try AgentLoopRequest(scope: UUID(), goal: "Заверши задачу «Проверить макет»",
             route: .remoteProposalOnly, tools: [.completeTask, .readTasks], remoteGoalReviewed: true)
        let proposal = try p.prepareAgentLoop(r)
        let output = #"{"tool":"complete_task","title":"Проверить макет"}"#
        let delta = try JSONSerialization.data(withJSONObject: ["type":"response.output_text.delta","delta":output])
        http.linesToSend = ["data: " + String(decoding:delta, as:UTF8.self), #"data: {"type":"response.completed"}"#]
        let result = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(result, request: r) == .completeTask(title: "Проверить макет"))
        let data = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with:data) as? [String: Any])
        let payload = try proposal.payload()
        #expect((json["input"] as? [[String:String]]) == [["role":"user","content":payload]])
        #expect(!String(decoding:data,as:UTF8.self).contains("read_tasks"))
        let second = try p.prepareAgentLoop(r)
        let wrong = #"{"tool":"complete_task","title":"Другой макет"}"#
        let bad = try JSONSerialization.data(withJSONObject: ["type":"response.output_text.delta","delta":wrong])
        http.linesToSend = ["data: " + String(decoding:bad, as:UTF8.self), #"data: {"type":"response.completed"}"#]
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(second, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 3)
    }

    @Test func planRenameHasBoundThreeFieldSchemaAndRejectsChangedNewTitle() async throws {
        let http = StubHTTP(), p = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try p.restore(); p.allowIncludedUsage(true)
        try http.catalog(); try await p.loadModels()
        let r = try AgentLoopRequest(scope: UUID(), goal: "Переименуй задачу «Эскиз» в «Макет»",
             route: .remoteProposalOnly, tools: [.renameTask], remoteGoalReviewed: true)
        let proposal = try p.prepareAgentLoop(r)
        #expect(proposal.schema["required"] as? [String] == ["tool","title","value"])
        let output = #"{"tool":"rename_task","title":"Эскиз","value":"Макет"}"#
        let delta = try JSONSerialization.data(withJSONObject: ["type":"response.output_text.delta","delta":output])
        http.linesToSend = ["data: " + String(decoding:delta, as:UTF8.self), #"data: {"type":"response.completed"}"#]
        let result = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(result, request: r) == .renameTask(title: "Эскиз", newTitle: "Макет"))
        let second = try p.prepareAgentLoop(r)
        let wrong = #"{"tool":"rename_task","title":"Эскиз","value":"Другой макет"}"#
        let bad = try JSONSerialization.data(withJSONObject: ["type":"response.output_text.delta","delta":wrong])
        http.linesToSend = ["data: " + String(decoding:bad, as:UTF8.self), #"data: {"type":"response.completed"}"#]
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(second, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 3)
    }

    @Test func revokedDispatchAndRefusalCannotReturnProposal() async throws {
        let http = StubHTTP(), p = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try p.restore(); p.allowIncludedUsage(true)
        try http.catalog(); try await p.loadModels()
        let r = try AgentLoopRequest(scope: UUID(), goal: "Синтетический макет",
            route: .remoteProposalOnly, remoteGoalReviewed: true)
        let proposal = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { false })
        }
        #expect(http.sent.count == 1)
        http.linesToSend = [#"data: {"type":"response.refusal.delta","delta":"Нельзя"}"#]
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 2)
    }
}
