import Foundation
import MainDomain
import Testing
@testable import MainApp
@testable import MainCore

@MainActor private final class OpenRouterAppTransport: Transport {
    var requests: [URLRequest] = []
    var streamFailure: Failure?
    var toolArguments = #"{"tool":"create_task","title":"Подготовить синтетический макет"}"#
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let object: [String: Any]
        switch request.url?.path {
        case "/api/v1/key": object = ["data": ["label": "synthetic"]]
        case "/api/v1/models":
            object = ["data": [["id": "openrouter/free", "name": "Synthetic free router",
                               "pricing": ["prompt": "0", "completion": "0"], "context_length": 32768,
                               "supported_parameters": ["tools", "tool_choice"]],
                                ["id": "fixture/alternate:free", "name": "Synthetic alternate free model",
                                 "pricing": ["prompt": "0", "completion": "0"], "context_length": 32768,
                                 "supported_parameters": ["tools", "tool_choice"]]]]
        case "/api/v1/chat/completions":
            object = ["model": "openrouter/free", "choices": [[
                "index": 0, "finish_reason": "tool_calls", "message": [
                    "tool_calls": [["type": "function", "function": [
                        "name": "main_action", "arguments": toolArguments]]]]
            ]], "usage": ["prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15, "cost": 0]]
        default: throw Failure.denied
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        if let streamFailure { throw streamFailure }
        for line in [
            #"data: {"model":"openrouter/free","choices":[{"index":0,"delta":{"content":"Проверенный синтетический ответ."}}]}"#,
            #"data: {"model":"openrouter/free","choices":[{"index":0,"finish_reason":"stop","delta":{}}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":4,"completion_tokens":2,"total_tokens":6,"cost":0}}"#,
            "data: [DONE]"
        ] { if try read(line) { return } }
    }
}

@MainActor private final class OpenRouterFallbackLocalTransport: Transport {
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        guard request.url?.path == "/api/tags" else { throw Failure.denied }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "models": [["name": LocalProvider.Model.compact.rawValue, "digest": LocalProvider.Model.compact.digest]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request); throw Failure.denied
    }
}

private actor OpenRouterAppOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct OpenRouterClientTests {
    private func ready(_ http: OpenRouterAppTransport) async throws -> OpenRouterProvider {
        let provider = OpenRouterProvider(http: http)
        try provider.configure(key: "fixture-" + UUID().uuidString)
        try await provider.refreshCatalog()
        return provider
    }
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
    @Test func ordinaryComposerUsesSelectedOpenRouterAndNeverIncludesPrivateMemory() async throws {
        let http = OpenRouterAppTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-openrouter-chat-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: OpenRouterAppOfflineServer())
        main.workspace = space
        var secret = Draft("Синтетическая скрытая запись проекта", kind: .fact)
        secret.sensitivity = .device; secret.localContext = true
        let card = try space.propose(.init(.remember, data: secret))
        _ = try await space.confirm(card)
        main.chat.reset(to: provider)
        main.chat.draft = "Расскажи про макет."
        #expect(main.canSubmit && main.mode == .openrouter)
        main.submit()
        try await wait { !main.chat.streaming }
        let actual = try #require(main.chat.exchanges.last)
        #expect(actual.state == .complete && !actual.localOperation && actual.contextCount == 0)
        #expect(actual.answer == "Проверенный синтетический ответ.")
        #expect(http.requests.count == 3 && provider.usage.totalTokens == 6)
        let bytes = try #require(http.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.last?["content"] == "Расскажи про макет.")
        #expect(!String(decoding: bytes, as: UTF8.self).contains(secret.text))
    }

    @Test func reviewedOpenRouterToolProposalCommitsOneActualLocalTask() async throws {
        let http = OpenRouterAppTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-openrouter-agent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: OpenRouterAppOfflineServer())
        main.workspace = space
        main.chat.reset(to: provider)
        main.chat.draft = "Облачный агент: создай задачу Подготовить синтетический макет"
        main.submit()
        let preview = try #require(main.remoteAgentPreview)
        #expect(http.requests.count == 2 && space.records.isEmpty)
        main.approveRemoteAgentGoal(preview)
        let work = try #require(main.agentChatTask)
        try await wait { main.agentChatReview.pending != nil }
        #expect(http.requests.count == 3 && space.records.isEmpty)
        main.agentChatReview.resolve(true)
        await work.value
        #expect(space.records.count == 1 && space.records.first?.current?.text == "Подготовить синтетический макет")
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 1") == true)
        #expect(provider.usage.requests == 1 && http.requests.count == 3)
    }

    @Test func cloudQuotaSwitchesToLocalWithoutResendingTheDraft() async throws {
        let http = OpenRouterAppTransport(), provider = try await ready(http)
        let localHTTP = OpenRouterFallbackLocalTransport()
        let main = Client(local: LocalProvider(endpoint: LocalProvider.origin, http: localHTTP), openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-openrouter-fallback-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        main.workspace = try Workspace(directory: root, keys: ProfileKeys(), server: OpenRouterAppOfflineServer())
        main.chat.reset(to: provider)
        http.streamFailure = .quota
        let original = "Синтетический вопрос для fallback"
        main.chat.draft = original
        main.submit()
        try await wait { main.mode == .local && !main.busy }
        #expect(main.chat.draft == original && http.requests.count == 3)
        #expect(localHTTP.requests.allSatisfy { $0.url?.path == "/api/tags" })
        #expect(main.local.capabilities.ready && main.chat.exchanges.isEmpty)
    }
    @Test func explicitProjectAndImportedCopyStayLocalWithOpenRouterSelected() async throws {
        let http = OpenRouterAppTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-openrouter-project-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: OpenRouterAppOfflineServer())
        main.workspace = space
        main.chat.reset(to: provider)
        let id = try space.createProject(title: "Fixture Alpha", goal: "Hidden synthetic goal", confidential: false)
        let project = try #require(space.projects(confidential: false).first)
        try space.editProject(id, revision: project.revision, edit: .addFile(try ProjectTextCopy(name: "README.md", text: "Synthetic confidential source fixture")), chat: Dialogue(LocalProvider()), confidential: false)
        try space.setAgentLoopProjectRead(true)
        main.chat.draft = "Покажи файл «README.md» проекта «Fixture Alpha»"
        #expect(main.canSubmit)
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true)
        #expect(main.chat.exchanges.last?.answer.contains("Synthetic confidential source fixture") == true)
        #expect(http.requests.count == 2)
        main.chat.draft = "Расскажи анекдот."
        main.submit()
        try await wait { !main.chat.streaming }
        let body = try #require(http.requests.last?.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        #expect(http.requests.count == 3)
        #expect(!text.contains("Synthetic confidential source fixture") && !text.contains("Fixture Alpha"))
    }

    @Test func hiddenModelDraftPreventsSilentProviderSwitchOrAutoRouting() async throws {
        let http = OpenRouterAppTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-openrouter-park-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: OpenRouterAppOfflineServer())
        main.workspace = space; main.chat.reset(to: provider)
        main.chat.draft = "Синтетический черновик первого варианта."
        let result = try main.chat.switchOpenRouterModel(to: "fixture/alternate:free", profile: space.navigationIdentity,
            confidential: false, archived: [], select: { try provider.choose("fixture/alternate:free") })
        #expect(!result.blocked && main.chat.draft.isEmpty)
        #expect(main.temporaryArchive.isEmpty && main.hasParkedConversations)
        #expect(!main.canStageAutoRoutedDraft)
        main.switchFromOpenRouterToLocal(reason: "Синтетическое ограничение")
        #expect(main.mode == .openrouter && main.hasParkedConversations)
        main.change(to: .local)
        #expect(main.mode == .openrouter && main.pendingMode == .local && main.hasParkedConversations)
        #expect(http.requests.count == 2)
    }

    /// One day-to-day scenario crosses the real local observation journal,
    /// task transaction, chat navigation and OpenRouter transport boundary.
    /// No API key, account, model, microphone or network is involved.
    @Test func manualDeadlineTaskAndFollowupStayLocalThenOrdinaryOpenRouterWorks() async throws {
        let http = OpenRouterAppTransport(), provider = try await ready(http)
        let main = Client(openRouter: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-openrouter-day-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = OpenRouterAppOfflineServer()
        let space = try Workspace(directory: root, keys: keys, server: server)
        main.workspace = space; main.chat.reset(to: provider)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let due = now.addingTimeInterval(3600)
        let fmt = ISO8601DateFormatter()
        try await space.enableManualObservation(.finance, confidential: false)
        let initial = try await space.manualObservationPage(.finance, confidential: false)
        let metadata = try ManualObservationImport.parse(
            "MAIN-METADATA-v1\ndeadline " + fmt.string(from: now) + " " + fmt.string(from: due),
            source: .finance, now: now)
        _ = try await space.importManualObservation(metadata, page: initial, confidential: false, now: now)
        let current = try await space.manualObservationPage(.finance, confidential: false)
        let pending = try #require(current.pending.first)
        let preview = try #require(space.manualDeadlineTaskPreview(pending, page: current, confidential: false))
        let task = try space.createManualDeadlineTask(preview, ownerConfirmed: true, confidential: false, now: now)
        #expect(task.delivery == .device && space.records.count == 1)
        let memory = try MemoryImport.curated("Я предпочитаю синтетические закрытые заметки", now: now)
        _ = try space.importMemory(memory.candidates, confidential: false, now: now)
        main.chat.draft = "Покажи задачи"
        main.submit()
        #expect(main.chat.exchanges.last?.localOperation == true)
        #expect(main.chat.exchanges.last?.answer.contains(preview.title) == true)
        print("SYNTHETIC_LIST_SCOPE", main.localTaskNavigation != nil,
            "generation", main.localTaskNavigation?.generation ?? -1, space.generation,
            "model", main.localTaskNavigation?.model ?? "nil", provider.capabilities.model,
            "matchesSession", main.localTaskNavigation?.session == provider.sessionID,
            "matchesConversation", main.localTaskNavigation?.conversationID == main.chat.conversationID,
            "matchesProfile", main.localTaskNavigation?.profile == space.navigationIdentity,
            "matchesGrants", main.localTaskNavigation?.grants == space.grants)
        let diagnosticTime = Date()
        let diagnosticReview = space.taskTriage(confidential: false, now: diagnosticTime)
        let diagnosticRecords = space.operationalRecords(confidential: false, now: diagnosticTime)
        print("SYNTHETIC_LIST_EVIDENCE", diagnosticReview.items.count, diagnosticRecords.count,
            diagnosticReview.items.first.map { diagnosticRecords.contains($0.record) } ?? false)
        if var flow = main.localTaskNavigation?.flow {
            print("SYNTHETIC_DIRECT_FOLLOW", flow.reply(.recommend, review: diagnosticReview, records: diagnosticRecords, now: diagnosticTime))
        }
        main.chat.draft = "Из чего бы ты предложил начать"
        main.submit()
        print("SYNTHETIC_ACTUAL_FOLLOW", main.chat.exchanges.last?.answer ?? "nil")
        #expect(main.chat.exchanges.last?.localOperation == true)
        #expect(main.chat.exchanges.last?.answer.contains(preview.title) == true)
        #expect(http.requests.count == 2)
        main.chat.draft = "Объясни замыкания на вымышленном примере."
        main.submit()
        try await wait { !main.chat.streaming }
        let response = try #require(main.chat.exchanges.last)
        #expect(response.state == .complete && !response.localOperation && response.contextCount == 0)
        let wire = String(decoding: try #require(http.requests.last?.httpBody), as: UTF8.self)
        #expect(http.requests.count == 3 && !wire.contains(preview.title) &&
                !wire.contains("синтетические закрытые заметки"))
        let restored = try Workspace(directory: root, keys: keys, server: server)
        #expect(restored.records.first { $0.id == task.target }?.current?.due == due)
        let totals = restored.modelBudgetState.ledger.totals(contour: .personal, at: Date(), monthly: true)
        #expect(totals.requests == 1 && totals.pendingRequests == 0 &&
                totals.knownInputTokens == 4 && totals.knownOutputTokens == 2)
        #expect(restored.modelBudgetState.ledger.totals(contour: .engineering, at: Date(), monthly: true).requests == 0)
    }

}
