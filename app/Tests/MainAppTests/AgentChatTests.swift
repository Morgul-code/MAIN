import Foundation
import MainDomain
import Testing
@testable import MainApp
@testable import MainCore

@MainActor private final class AgentChatFixtureTransport: Transport {
    var replies: [String]
    var payloads: [String] = []
    init(_ replies: [String]) { self.replies = replies }
    func fetch(_ request: URLRequest) async throws -> Reply {
        if request.url?.path == "/api/tags" {
            return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
                "models": [["name": LocalProvider.Model.compact.rawValue, "digest": LocalProvider.Model.compact.digest]]
            ]))
        }
        guard request.url?.path == "/api/chat", !replies.isEmpty, let body = request.httpBody else { throw Failure.denied }
        payloads.append(String(decoding: body, as: UTF8.self))
        let reply = replies.removeFirst()
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "message": ["content": reply], "done": true, "done_reason": "stop"
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}

private actor AgentChatOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct AgentChatTests {
    private func local(_ transport: AgentChatFixtureTransport) -> LocalProvider {
        .init(endpoint: LocalProvider.origin, http: transport)
    }

    private func fixture(_ main: Client, directory: URL) throws -> Workspace {
        let space = try Workspace(directory: directory, keys: ProfileKeys(), server: AgentChatOfflineServer())
        main.workspace = space
        return space
    }

    @Test func ordinaryComposerUsesRealLocalToolThenGroundedAdvice() async throws {
        let transport = AgentChatFixtureTransport([
            #"{"tool":"read_tasks"}"#,
            #"{"tool":"finish","answer":"Начни с разрешённого дела."}"#
        ])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-agent-chat-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        var allowed = Draft("Синтетическое разрешённое дело", kind: .task)
        allowed.sensitivity = .device; allowed.localContext = true
        var denied = Draft("Синтетическое скрытое дело", kind: .task)
        denied.sensitivity = .device; denied.localContext = false
        for item in [allowed, denied] {
            let review = try space.propose(.init(.createTask, data: item))
            _ = try await space.confirm(review)
        }
        try space.setAgentPreferences(autoCreate: false, localContext: true)
        main.chat.draft = "Посмотри мои задачи и составь план"
        #expect(main.canSubmit)
        main.submit()
        let work = try #require(main.agentChatTask)
        await work.value
        #expect(main.agentChatTask == nil && transport.payloads.count == 2)
        // Decode the transport JSON; JSONEncoder may escape text differently.
        let firstJSON = try JSONSerialization.jsonObject(with: Data(transport.payloads[0].utf8)) as? [String: Any]
        let first = try #require(firstJSON)
        let firstMessages = try #require(first["messages"] as? [[String: String]])
        #expect(firstMessages.last?["content"]?.contains(allowed.text) == false)
        let secondJSON = try JSONSerialization.jsonObject(with: Data(transport.payloads[1].utf8)) as? [String: Any]
        let second = try #require(secondJSON)
        let secondMessages = try #require(second["messages"] as? [[String: String]])
        #expect(secondMessages.last?["content"]?.contains(allowed.text) == true)
        #expect(secondMessages.last?["content"]?.contains(denied.text) == false)
        #expect(main.chat.exchanges.last?.localOperation == true)
        #expect(main.chat.exchanges.last?.answer.contains(allowed.text) == true)
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 0") == true)
        #expect(space.records.count == 2)
    }

    @Test func exactStandingWriteCommitsOnceAndReportsRealReceipt() async throws {
        let title = "Проверить синтетический макет"
        let transport = AgentChatFixtureTransport([
            #"{"tool":"create_task","title":"Проверить синтетический макет"}"#,
            #"{"tool":"finish"}"#
        ])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-agent-chat-write-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        try space.setAgentPreferences(autoCreate: true, localContext: false)
        main.chat.draft = "Автопилот: создай задачу " + title
        main.submit()
        let work = try #require(main.agentChatTask)
        await work.value
        #expect(main.agentChatReview.pending == nil)
        #expect(space.records.count == 1 && space.records.first?.current?.text == title)
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённое сохранение на Mac: " + title) == true)
        #expect(transport.payloads.count == 2)
    }

    @Test func serviceNavigationDoesNotDispatchLocalOrCloudModel() throws {
        let transport = AgentChatFixtureTransport([])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-agent-service-nav-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try fixture(main, directory: root)
        main.chat.draft = "Заверши задачу в Todoist: чертёж"
        main.submit()
        #expect(main.agentServiceWriteRequest?.kind == .todoistComplete)
        #expect(transport.payloads.isEmpty)
        main.agentServiceWriteRequest = nil
        main.chat.draft = "Открой Google Drive"
        main.submit()
        #expect(main.driveMetadataOpen && transport.payloads.isEmpty)
        main.driveMetadataOpen = false
        main.chat.draft = "Автопилот: создай задачу в Todoist"
        main.submit()
        #expect(main.agentChatTask == nil && transport.payloads.isEmpty)
    }

    @Test func unsupportedWriteFromReadOnlyGoalNeverCommits() async throws {
        let transport = AgentChatFixtureTransport([#"{"tool":"create_task","title":"Незапрошенная запись"}"#])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-agent-chat-denied-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        // A daily plan now obtains a confirmed read-only snapshot before
        // asking the model. Seed an actual accessible, overdue device task
        // so this test reaches the malicious model response, not the
        // earlier fail-closed "no confirmed snapshot" branch.
        var existing = Draft("Проверить синтетический образец", kind: .task)
        existing.sensitivity = .device; existing.localContext = true
        existing.due = Date().addingTimeInterval(-60)
        let card = try space.propose(.init(.createTask, data: existing))
        _ = try await space.confirm(card)
        let original = space.records
        try space.setAgentPreferences(autoCreate: true, localContext: true)
        main.chat.draft = "Спланируй мой день"
        main.submit()
        let work = try #require(main.agentChatTask)
        await work.value
        #expect(space.records == original && original.count == 1 && main.agentChatReview.pending == nil)
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 0") == true)
        #expect(transport.payloads.count == 1)
        let actual = try #require(transport.payloads.first)
        let json = try #require(JSONSerialization.jsonObject(with: Data(actual.utf8)) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.last?["content"]?.contains(existing.text) == true)
        #expect(main.chat.exchanges.last?.answer.contains("неподдерживаемое действие") == true)
    }

    @Test func emptyUnconfirmedDayStopsBeforeModelAndDoesNotInventFreeTime() async throws {
        let transport = AgentChatFixtureTransport([#"{"tool":"create_task","title":"Незапрошенная запись"}"#])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-agent-day-unconfirmed-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        try space.setAgentPreferences(autoCreate: true, localContext: true)
        main.chat.draft = "Спланируй мой день"
        main.submit()
        let work = try #require(main.agentChatTask)
        await work.value
        #expect(space.records.isEmpty && main.agentChatReview.pending == nil)
        #expect(transport.payloads.isEmpty)
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 0") == true)
        #expect(main.chat.exchanges.last?.answer.contains("Инструмент недоступен") == true)
    }
    @Test func exactPriorityUsesNoModelAndRequiresRealLocalSelection() async throws {
        let transport = AgentChatFixtureTransport([])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-agent-priority-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        var draft = Draft("Проверить синтетический образец", kind: .task)
        draft.sensitivity = .device; draft.localContext = true
        let card = try space.propose(.init(.createTask, data: draft))
        _ = try await space.confirm(card)
        main.chat.draft = "Установи приоритет задачи «Проверить синтетический образец»: высокий"
        #expect(main.canSubmit)
        main.submit()
        let work = try #require(main.agentChatTask)
        defer { work.cancel(); main.agentExistingReview.resolve(nil) }
        for _ in 0..<100 where main.agentExistingReview.step == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let candidate = try #require(main.agentExistingReview.candidates.first)
        #expect(space.records.first?.current?.priority == .normal && transport.payloads.isEmpty)
        main.agentExistingReview.resolve(candidate.selection)
        await work.value
        #expect(space.records.first?.current?.priority == .high && transport.payloads.isEmpty)
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 1") == true)
        main.chat.draft = "Установи срок задачи «Проверить синтетический образец»: 21.01.2030 18:30 МСК"
        main.submit()
        let deadlineWork = try #require(main.agentChatTask)
        defer { deadlineWork.cancel(); main.agentExistingReview.resolve(nil) }
        for _ in 0..<100 where main.agentExistingReview.step == nil { try await Task.sleep(for: .milliseconds(20)) }
        let deadlineCandidate = try #require(main.agentExistingReview.candidates.first)
        #expect(space.records.first?.current?.due == nil && transport.payloads.isEmpty)
        main.agentExistingReview.resolve(deadlineCandidate.selection)
        await deadlineWork.value
        let date = try #require(AgentTaskDeadline(literal: "21.01.2030 18:30"))
        #expect(space.records.first?.current?.due == date.date && space.records.first?.current?.priority == .high)
        #expect(transport.payloads.isEmpty && main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 1") == true)
    }

    @Test func orderedPacketStopsAndResumesOnlyRemainingLocalWrites() async throws {
        let transport = AgentChatFixtureTransport([])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-packet-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        try space.setAgentPreferences(autoCreate: true, localContext: false)
        main.chat.draft = "Автопилот: пакет:\nзадача: Синтетический эскиз\nпроект: Синтетическая керамика\nшаг: Синтетическая керамика → Синтетический обжиг"
        #expect(main.canSubmit)
        main.submit()
        let work = try #require(main.agentChatTask)
        defer { work.cancel(); main.agentChatReview.resolve(false) }
        for _ in 0..<100 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let first = try #require(main.agentChatReview.pending)
        #expect(first.action == .createTask(title: "Синтетический эскиз"))
        #expect(space.records.isEmpty && space.projects(confidential: false).isEmpty)
        main.agentChatReview.resolve(true, expected: first.key)
        for _ in 0..<100 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let second = try #require(main.agentChatReview.pending)
        #expect(second.action == .createProject(title: "Синтетическая керамика"))
        #expect(space.records.count == 1 && space.projects(confidential: false).isEmpty)
        main.agentChatReview.resolve(false, expected: second.key)
        await work.value
        #expect(main.agentOrderedCheckpoint?.remaining == [.createProject(title: "Синтетическая керамика"), .addProjectStep(projectTitle: "Синтетическая керамика", stepTitle: "Синтетический обжиг")])
        #expect(main.chat.exchanges.last?.answer.contains("Подтверждённых изменений: 1") == true)
        main.chat.draft = "Автопилот: продолжить пакет"
        main.submit()
        let resumed = try #require(main.agentChatTask)
        defer { resumed.cancel(); main.agentChatReview.resolve(false); main.agentExistingReview.resolve(nil) }
        for _ in 0..<100 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let pending = try #require(main.agentChatReview.pending)
        #expect(pending.action == second.action && pending.key.run != second.key.run)
        main.agentChatReview.resolve(true, expected: pending.key)
        for _ in 0..<100 where main.agentExistingReview.step == nil { try await Task.sleep(for: .milliseconds(20)) }
        let step = try #require(main.agentExistingReview.step)
        #expect(step.action == .addProjectStep(projectTitle: "Синтетическая керамика", stepTitle: "Синтетический обжиг"))
        let selection = try #require(main.agentExistingReview.candidates.first(where: { $0.status == .selectable }))
        main.agentExistingReview.resolve(selection.selection, expected: step.key)
        await resumed.value
        #expect(main.agentOrderedCheckpoint == nil && space.records.count == 1)
        #expect(space.projects(confidential: false).contains { $0.title == "Синтетическая керамика" && $0.steps.contains { $0.title == "Синтетический обжиг" } })
        #expect(transport.payloads.isEmpty && main.chat.exchanges.last?.answer.contains("Все шаги утверждённого пакета выполнены") == true)
        main.chat.draft = "Автопилот: продолжить пакет"
        main.submit()
        #expect(main.agentChatTask == nil && space.records.count == 1)
    }

    @Test func modelPacketPlansOnceWithoutPrivateContextThenReviewsEachWrite() async throws {
        let transport = AgentChatFixtureTransport([
            #"[{"tool":"create_task","title":"Синтетический эскиз"},{"tool":"create_task","title":"Синтетический обжиг"}]"#
        ])
        let main = Client(local: local(transport))
        let root = URL.temporaryDirectory.appendingPathComponent("main-model-packet-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        var hidden = Draft("Синтетические приватные заметки", kind: .fact)
        hidden.sensitivity = .device; hidden.localContext = true
        _ = try await space.confirm(space.propose(.init(.remember, data: hidden)))
        try space.setAgentPreferences(autoCreate: true, localContext: true)
        main.chat.draft = "Автопилот: спланируй пакет: Разбей изготовление керамики на задачи"
        main.submit()
        defer { main.agentChatTask?.cancel(); main.agentChatReview.resolve(false) }
        for _ in 0..<150 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let first = try #require(main.agentChatReview.pending)
        let work = try #require(main.agentChatTask)
        #expect(transport.payloads.count == 1 && space.records.count == 1)
        let payload = try #require(transport.payloads.first)
        #expect(!payload.contains(hidden.text))
        let json = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.last?["content"] == "Разбей изготовление керамики на задачи")
        #expect(main.chat.exchanges.last?.answer.contains("Локальная модель предложила") == true)
        main.agentChatReview.resolve(true, expected: first.key)
        for _ in 0..<100 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let second = try #require(main.agentChatReview.pending)
        #expect(second.action == .createTask(title: "Синтетический обжиг"))
        main.agentChatReview.resolve(false, expected: second.key)
        await work.value
        #expect(main.agentOrderedCheckpoint?.fromModel == true && space.records.count == 2)
        main.chat.draft = "Автопилот: продолжить пакет"
        main.submit()
        let resumed = try #require(main.agentChatTask)
        defer { resumed.cancel(); main.agentChatReview.resolve(false) }
        for _ in 0..<100 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        let remaining = try #require(main.agentChatReview.pending)
        #expect(remaining.action == second.action && remaining.key.run != second.key.run)
        main.agentChatReview.resolve(true, expected: remaining.key)
        await resumed.value
        #expect(transport.payloads.count == 1 && space.records.count == 3)
        #expect(space.records.filter { $0.current?.isTask == true }.allSatisfy {
            $0.current?.source.contains("предложение модели") == true && $0.current?.sensitivity == .device
        })
        #expect(main.chat.exchanges.last?.answer.contains("Всего подтверждено в пакете: 2") == true)
    }

    @Test func orderedResumeRejectsSameModelRekeyAndWorkspaceRevisionDrift() async throws {
        let transport = AgentChatFixtureTransport([])
        let cloud = OpenRouterProvider(http: transport)
        let key = "fixture-" + UUID().uuidString
        try cloud.configure(key: key)
        let main = Client(local: local(transport), openRouter: cloud)
        let root = URL.temporaryDirectory.appendingPathComponent("main-packet-stale-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, directory: root)
        main.chat.reset(to: cloud)
        func stopBeforeWrite() async throws {
            main.chat.draft = "Автопилот: пакет:\nзадача: Синтетический эскиз\nзадача: Синтетическая керамика"
            main.submit()
            let work = try #require(main.agentChatTask)
            defer { work.cancel(); main.agentChatReview.resolve(false) }
            for _ in 0..<100 where main.agentChatReview.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
            let step = try #require(main.agentChatReview.pending)
            main.agentChatReview.resolve(false, expected: step.key)
            await work.value
            #expect(main.agentOrderedCheckpoint != nil)
        }
        try await stopBeforeWrite()
        let model = cloud.capabilities.model
        let firstSession = cloud.sessionID
        // Reconfiguring the identical key rotates the UUID while keeping
        // the exact selected model slug, without a network request.
        try cloud.configure(key: key)
        #expect(cloud.capabilities.model == model && cloud.sessionID != firstSession)
        main.chat.draft = "Автопилот: продолжить пакет"
        main.submit()
        #expect(main.agentChatTask == nil && main.agentOrderedCheckpoint == nil && space.records.isEmpty)
        try await stopBeforeWrite()
        var another = Draft("Синтетическая новая запись", kind: .task); another.sensitivity = .device
        _ = try await space.confirm(space.propose(.init(.createTask, data: another)))
        main.chat.draft = "Автопилот: продолжить пакет"
        main.submit()
        #expect(main.agentOrderedCheckpoint == nil && main.agentChatTask == nil && space.records.count == 1)
        #expect(transport.payloads.isEmpty)
    }

}
