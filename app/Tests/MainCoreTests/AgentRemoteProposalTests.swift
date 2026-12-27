import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class RemoteProposalHTTP: Transport {
    var sent: [URLRequest] = []
    var output = #"{"tool":"create_task","title":"Описать макет"}"#
    var status = 200
    var callback: (() -> Void)?
    func fetch(_ request: URLRequest) async throws -> Reply {
        sent.append(request)
        callback?()
        return .init(status: status, body: try JSONSerialization.data(withJSONObject: [
            "modelVersion": GeminiProbe.Model.lite.rawValue, "candidates": [[
                "finishReason":"STOP", "content":["role":"model", "parts":[["text":output]]]
            ]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw URLError(.unsupportedURL)
    }
}

@MainActor struct AgentRemoteProposalTests {
    private func request(tools: Set<AgentLoopTool> = [.createTask, .finish]) throws -> AgentLoopRequest {
        try .init(scope: UUID(), goal: "Создать задачу для вымышленного макета", route: .remoteProposalOnly,
                  tools: tools, remoteGoalReviewed: true)
    }
    private func provider(_ http: RemoteProposalHTTP) throws -> GeminiChatProvider {
        let p = GeminiChatProvider(probe: GeminiProbe(http: http))
        try p.configure(key: "fixture-" + UUID().uuidString)
        p.allowFree(true)
        return p
    }

    @Test func exactPayloadAndOneUsageThroughGeminiAdapter() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http)
        let r = try request(tools: [.createTask, .readMemory, .readTasks, .finish])
        let preview = try p.prepareAgentLoop(r)
        #expect(preview.goal == r.goal && http.sent.isEmpty)
        let raw = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(raw, request: r) == .createTask(title: "Описать макет"))
        #expect(http.sent.count == 1)
        let data = try #require(http.sent[0].httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let content = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(content.first?["parts"] as? [[String: String]])
        #expect(content.count == 1 && parts.count == 1)
        let prompt = try #require(parts[0]["text"])
        let expected = preview.instructions + "\nЦель: " + (try preview.payload())
        #expect(prompt == expected)
        #expect(!prompt.contains("read_memory") && !prompt.contains("observations") && !prompt.contains(r.scope.uuidString))
        let config = try #require(body["generationConfig"] as? [String: Any])
        let schema = try #require(config["responseJsonSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let field = try #require(properties["tool"] as? [String: Any])
        #expect(field["enum"] as? [String] == ["create_task","finish"])
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 1)
    }

    @Test func deniedOrChangedConsentAndForeignSessionDoNotDispatch() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http), other = try provider(http)
        let r = try request()
        let preview = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { false })
        }
        await #expect(throws: Failure.denied) {
            _ = try await other.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        p.allowFree(false)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.isEmpty)
        #expect(throws: Failure.geminiBudget) { _ = try p.prepareAgentLoop(r) }
        p.allowFree(true)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        let changedModel = try p.prepareAgentLoop(r)
        p.choose(.flash); p.choose(.lite)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(changedModel, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.isEmpty)
        let local = try AgentLoopRequest(scope: UUID(), goal: "Synthetic goal")
        #expect(throws: Failure.denied) { _ = try p.prepareAgentLoop(local) }
    }

    @Test func malformedClaimReadAndUnapprovedWriteNeverReturnAction() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http), r = try request()
        for bad in [#"{"tool":"finish","answer":"Создал задачу"}"#,
                    #"{"tool":"finish","title":"Задача создана"}"#,
                    #"{"tool":"read_memory","query":"секрет"}"#,
                    #"{"tool":"create_project","title":"Не разрешён"}"#,
                    #"{"tool":"create_task","tool":"create_task","title":"Дубликат ключа"}"#,
                    #"{"tool":"create_task","title":"Макет","receipt":"сохранено"}"#] {
            http.output = bad
            let preview = try p.prepareAgentLoop(r)
            await #expect(throws: (any Error).self) {
                _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
            }
        }
        #expect(http.sent.count == 6)
        http.output = #"{"title":"","tool":"finish"}"#
        let preview = try p.prepareAgentLoop(r)
        #expect(try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true }) == #"{"tool":"finish"}"#)
    }

    @Test func remoteCompletionEchoesExactOwnerTitleWithoutReadingOrDispatchingOtherTools() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http)
        let goal = "Заверши задачу «Проверить макет»"
        let request = try AgentLoopRequest(scope: UUID(), goal: goal, route: .remoteProposalOnly,
                                           tools: [.completeTask, .readTasks, .finish], remoteGoalReviewed: true)
        http.output = #"{"tool":"complete_task","title":"Проверить макет"}"#
        let preview = try p.prepareAgentLoop(request)
        let raw = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(raw, request: request) == .completeTask(title: "Проверить макет"))
        #expect(http.sent.count == 1)
        let body = try #require(http.sent[0].httpBody)
        let rawBody = String(decoding: body, as: UTF8.self)
        #expect(!rawBody.contains("read_tasks") && !rawBody.contains(request.scope.uuidString))
        for bad in [#"{"tool":"complete_task","title":"Проверить другой макет"}"#,
                    #"{"tool":"create_task","title":"Проверить макет"}"#,
                    #"{"tool":"read_tasks"}"#,
                    #"{"tool":"complete_task","title":"Проверить макет","id":"001"}"#] {
            http.output = bad
            let once = try p.prepareAgentLoop(request)
            await #expect(throws: (any Error).self) {
                _ = try await p.proposeAgentLoop(once, valid: { true }, authorizeDispatch: { true })
            }
        }
        let mixed = try AgentLoopRequest(scope: UUID(), goal: goal, route: .remoteProposalOnly,
                                         tools: [.completeTask, .createTask], remoteGoalReviewed: true)
        #expect(throws: Failure.denied) { _ = try p.prepareAgentLoop(mixed) }
        let vague = try AgentLoopRequest(scope: UUID(), goal: "Заверши задачи", route: .remoteProposalOnly,
                                         tools: [.completeTask], remoteGoalReviewed: true)
        #expect(throws: Failure.denied) { _ = try p.prepareAgentLoop(vague) }
    }

    @Test func remoteEditsUseThreeStrictFieldsAndNeverSubstituteLiteralArguments() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http)
        let scenarios: [(String, AgentLoopTool, String, AgentLoopAction)] = [
            ("Переименуй задачу «Эскиз» в «Готовый макет»", .renameTask,
             #"{"tool":"rename_task","title":"Эскиз","value":"Готовый макет"}"#,
             .renameTask(title: "Эскиз", newTitle: "Готовый макет")),
            ("Добавь шаг «Эскиз» в проект «Керамика»", .addProjectStep,
             #"{"tool":"add_project_step","title":"Керамика","value":"Эскиз"}"#,
             .addProjectStep(projectTitle: "Керамика", stepTitle: "Эскиз")),
            ("Заверши шаг «Эскиз» в проекте «Керамика»", .completeProjectStep,
             #"{"tool":"complete_project_step","title":"Керамика","value":"Эскиз"}"#,
             .completeProjectStep(projectTitle: "Керамика", stepTitle: "Эскиз"))
        ]
        for (goal, tool, output, action) in scenarios {
            let r = try AgentLoopRequest(scope: UUID(), goal: goal, route: .remoteProposalOnly,
                                         tools: [tool, .finish], remoteGoalReviewed: true)
            http.output = output
            let proposal = try p.prepareAgentLoop(r)
            #expect(proposal.schema["required"] as? [String] == ["tool","title","value"])
            let raw = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
            #expect(try AgentLoopContract.parse(raw, request: r) == action)
            http.output = #"{"value":"","tool":"finish","title":""}"#
            let finish = try p.prepareAgentLoop(r)
            #expect(try await p.proposeAgentLoop(finish, valid: { true }, authorizeDispatch: { true }) == #"{"tool":"finish"}"#)
        }
        let r = try AgentLoopRequest(scope: UUID(), goal: scenarios[0].0, route: .remoteProposalOnly,
                                     tools: [.renameTask], remoteGoalReviewed: true)
        for bad in [#"{"tool":"rename_task","title":"Эскиз","value":"Другой макет"}"#,
                    #"{"tool":"rename_task","title":"Другой эскиз","value":"Готовый макет"}"#,
                    #"{"tool":"rename_task","title":"Эскиз","value":"Готовый макет","id":"001"}"#,
                    #"{"tool":"rename_task","title":"Эскиз","value":"Готовый макет","value":"Другой макет"}"#,
                    #"{"tool":"finish","title":""}"#,
                    #"{"tool":"finish","title":"","value":"Готово"}"#] {
            http.output = bad
            let proposal = try p.prepareAgentLoop(r)
            await #expect(throws: (any Error).self) {
                _ = try await p.proposeAgentLoop(proposal, valid: { true }, authorizeDispatch: { true })
            }
        }
        let mixed = try AgentLoopRequest(scope: UUID(), goal: scenarios[0].0, route: .remoteProposalOnly,
                                         tools: [.renameTask,.createTask], remoteGoalReviewed: true)
        #expect(throws: Failure.denied) { _ = try p.prepareAgentLoop(mixed) }
    }

    @Test func noRetryAfterQuotaOrConsentRevocationDuringRequest() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http), r = try request()
        http.status = 429
        let first = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.geminiQuota) {
            _ = try await p.proposeAgentLoop(first, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 1)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(first, valid: { true }, authorizeDispatch: { true })
        }
        http.status = 200; http.callback = { p.allowFree(false) }
        let second = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.cancelled) {
            _ = try await p.proposeAgentLoop(second, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 2)
    }
    @Test func remotePriorityMustEchoOwnerLiteralBeforeLocalReview() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http)
        let goal = "Установи приоритет задачи «Проверить макет»: высокий"
        let request = try AgentLoopRequest(scope: UUID(), goal: goal, route: .remoteProposalOnly,
                                           tools: [.setTaskPriority, .finish], remoteGoalReviewed: true)
        let preview = try p.prepareAgentLoop(request)
        http.output = #"{"tool":"set_task_priority","title":"Проверить макет","value":"низкий"}"#
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        let second = try p.prepareAgentLoop(request)
        http.output = #"{"tool":"set_task_priority","title":"Проверить макет","value":"высокий"}"#
        let raw = try await p.proposeAgentLoop(second, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(raw, request: request) == .setTaskPriority(title: "Проверить макет", priority: .high))
    }

    @Test func remoteDeadlineCannotAlterLiteralOwnerDate() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http)
        let goal = "Установи срок задачи «Проверить макет»: 21.01.2030 18:30 МСК"
        let request = try AgentLoopRequest(scope: UUID(), goal: goal, route: .remoteProposalOnly,
                                           tools: [.setTaskDeadline, .finish], remoteGoalReviewed: true)
        let preview = try p.prepareAgentLoop(request)
        http.output = #"{"tool":"set_task_deadline","title":"Проверить макет","value":"22.01.2030 18:30"}"#
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        let second = try p.prepareAgentLoop(request)
        http.output = #"{"tool":"set_task_deadline","title":"Проверить макет","value":"21.01.2030 18:30"}"#
        let raw = try await p.proposeAgentLoop(second, valid: { true }, authorizeDispatch: { true })
        let date = try #require(AgentTaskDeadline(literal: "21.01.2030 18:30"))
        #expect(try AgentLoopContract.parse(raw, request: request) == .setTaskDeadline(title: "Проверить макет", deadline: date))
    }

}
