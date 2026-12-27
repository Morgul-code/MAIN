import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

@MainActor private final class NaturalGeminiTransport: Transport {
    var requests: [URLRequest] = []
    var resultText = "{}"
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let content: [String: Any] = ["role": "model", "parts": [["text": resultText]]]
        let candidate: [String: Any] = ["finishReason": "STOP", "content": content]
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "modelVersion": "gemini-3.5-flash-lite", "candidates": [candidate]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
@MainActor private final class NaturalPlanTransport: Transport {
    var requests: [URLRequest] = []
    var resultText = "{}"
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        guard request.url?.path.hasSuffix("/models") == true else { throw Failure.denied }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "models": [["slug": "one", "display_name": "Visible", "visibility": "list"]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        let delta = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": resultText])
        if try read("data: " + String(decoding: delta, as: UTF8.self)) { return }
        guard try read(#"data: {"type":"response.completed"}"#) else { throw Failure.interrupted }
    }
}
@MainActor private final class NaturalPlanVault: Vault {
    var saved: Accounts? = Accounts(registrations: [
        Registration(client: "issued", subject: "synthetic",
                     login: Login(access: UUID().uuidString, refresh: UUID().uuidString, idToken: UUID().uuidString,
                                  nonce: UUID().uuidString, expires: Date().addingTimeInterval(1800), scopes: SIWC.direct))
    ], selected: 0)
    func load() throws -> Accounts? { saved }
    func save(_ accounts: Accounts) throws { saved = accounts }
}
private actor NaturalAgentOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}
@MainActor struct NaturalAgentCreationTests {
    private func wait(_ condition: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(4)
        while !condition() && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
    private func fixture(_ main: Client, root: URL) throws -> Workspace {
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: NaturalAgentOfflineServer())
        main.workspace = space
        return space
    }
    private func modelResult() throws -> String {
        let plan = #"[{"tool":"create_project","title":"Синтетическая керамика"},{"tool":"add_project_step","title":"Синтетическая керамика","value":"Синтетический эскиз"}]"#
        return String(decoding: try JSONEncoder().encode(["plan_json": plan]), as: UTF8.self)
    }

    private func reviewTwo(_ main: Client) async throws {
        try await wait { main.agentChatReview.pending != nil }
        let first = try #require(main.agentChatReview.pending)
        #expect(first.action == .createProject(title: "Синтетическая керамика"))
        let work = try #require(main.agentChatTask)
        defer { work.cancel(); main.agentChatReview.resolve(false) }
        main.agentChatReview.resolve(true, expected: first.key)
        try await wait { main.agentChatReview.pending != nil }
        let second = try #require(main.agentChatReview.pending)
        #expect(second.action == .createTask(title: "Синтетический эскиз"))
        main.agentChatReview.resolve(true, expected: second.key)
        await work.value
        #expect(main.agentChatTask == nil)
    }

    private func reviewLinked(_ main: Client, space: Workspace, resume: Bool) async throws {
        try await wait { main.agentChatReview.pending != nil }
        let first = try #require(main.agentChatReview.pending)
        #expect(first.action == .createProject(title: "Синтетическая керамика"))
        let work = try #require(main.agentChatTask)
        defer { work.cancel(); main.agentChatReview.resolve(false); main.agentExistingReview.resolve(nil) }
        main.agentChatReview.resolve(true, expected: first.key)
        try await wait { main.agentExistingReview.step != nil }
        let step = try #require(main.agentExistingReview.step)
        #expect(step.action == .addProjectStep(projectTitle: "Синтетическая керамика", stepTitle: "Синтетический эскиз"))
        let project = try #require(space.projects(confidential: false).first { $0.title == "Синтетическая керамика" })
        #expect(main.agentExistingReview.candidates.map(\.id) == [project.id])
        #expect(project.steps.isEmpty)
        if resume {
            main.agentExistingReview.resolve(nil, expected: step.key)
            await work.value
            #expect(main.agentOrderedCheckpoint?.linkedProjectID == project.id)
            main.chat.draft = "Автопилот: продолжить пакет"
            main.submit()
            let next = try #require(main.agentChatTask)
            defer { next.cancel(); main.agentExistingReview.resolve(nil) }
            try await wait { main.agentExistingReview.step != nil }
            let pending = try #require(main.agentExistingReview.step)
            let selected = try #require(main.agentExistingReview.candidates.first)
            #expect(selected.id == project.id && pending.action == step.action)
            main.agentExistingReview.resolve(selected.selection, expected: pending.key)
            await next.value
        } else {
            let selected = try #require(main.agentExistingReview.candidates.first)
            main.agentExistingReview.resolve(selected.selection, expected: step.key)
            await work.value
        }
        let created = try #require(space.projects(confidential: false).first { $0.id == project.id })
        #expect(created.steps.count == 1 && created.steps.first?.title == "Синтетический эскиз")
        #expect(main.agentOrderedCheckpoint == nil && main.agentChatTask == nil)
        #expect(main.chat.exchanges.last?.answer.contains("Всего подтверждено в пакете: 2") == true)
    }

    @Test func exactNaturalProjectAndTaskStayLocalEvenWithoutCloudConsent() async throws {
        let http = NaturalGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        let main = Client(gemini: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-natural-exact-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, root: root)
        try provider.configure(key: "fixture-" + UUID().uuidString); main.chat.reset(to: provider)
        main.chat.draft = "Создай проект «Синтетическая керамика» и создай задачу «Синтетический эскиз»"
        #expect(main.canSubmit && !provider.confirmed)
        main.submit()
        #expect(main.agentOrderedRemotePreview == nil && http.requests.isEmpty && space.records.isEmpty)
        try await reviewTwo(main)
        #expect(http.requests.isEmpty && space.records.count == 1)
        #expect(space.projects(confidential: false).contains { $0.title == "Синтетическая керамика" })
        #expect(space.records.first?.current?.source.contains("слова владельца") == true)
        #expect(main.chat.exchanges.last?.answer.contains("точный пакет без модели") == true)
        main.chat.draft = "Создай задачу «Синтетический обжиг»"
        main.submit()
        try await wait { main.agentChatReview.pending != nil }
        let pending = try #require(main.agentChatReview.pending)
        let work = try #require(main.agentChatTask)
        defer { work.cancel(); main.agentChatReview.resolve(false) }
        #expect(pending.action == .createTask(title: "Синтетический обжиг"))
        main.agentChatReview.resolve(true, expected: pending.key)
        await work.value
        #expect(http.requests.isEmpty && space.records.count == 2)
    }

    @Test func ordinaryGeminiProjectPlanUsesSelectedModelOnlyAfterGoalReview() async throws {
        let http = NaturalGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        let main = Client(gemini: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-natural-gemini-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, root: root)
        try provider.configure(key: "fixture-" + UUID().uuidString)
        provider.allowFree(true); main.chat.reset(to: provider)
        var hidden = Draft("Синтетическая скрытая запись", kind: .fact); hidden.sensitivity = .device; hidden.localContext = true
        _ = try await space.confirm(space.propose(.init(.remember, data: hidden)))
        http.resultText = try modelResult()
        let goal = "Создай проект Синтетическая керамика и разбей его на задачи"
        main.chat.draft = goal
        main.submit()
        let stale = try #require(main.agentOrderedRemotePreview)
        #expect(stale.mode == .gemini && stale.goal == goal && http.requests.isEmpty)
        provider.allowFree(false); provider.allowFree(true)
        main.approveRemoteOrderedPacket(stale)
        #expect(http.requests.isEmpty && main.agentChatTask == nil)
        main.submit()
        let preview = try #require(main.agentOrderedRemotePreview)
        main.approveRemoteOrderedPacket(preview)
        defer { main.agentChatTask?.cancel(); main.agentChatReview.resolve(false) }
        try await reviewLinked(main, space: space, resume: true)
        #expect(http.requests.count == 1 && space.records.count == 1)
        let body = try #require(http.requests.first?.httpBody)
        let payload = String(decoding: body, as: UTF8.self)
        #expect(!payload.contains(hidden.text) && payload.contains("plan_json"))
        #expect(main.chat.exchanges.last?.answer.contains("Gemini получил только отдельно подтверждённую цель") == true)
    }

    @Test func ordinaryChatGPTProjectPlanUsesRegisteredProviderAndRejectsStaleCatalog() async throws {
        let http = NaturalPlanTransport(), provider = PlanProvider(vault: NaturalPlanVault(), http: http)
        try provider.restore(); provider.allowIncludedUsage(true); try await provider.loadModels()
        let main = Client(plan: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-natural-plan-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, root: root); main.chat.reset(to: provider)
        http.resultText = try modelResult()
        let goal = "Создай проект Синтетическая керамика и разбей его на задачи"
        main.chat.draft = goal
        main.submit()
        let stale = try #require(main.agentOrderedRemotePreview)
        #expect(stale.mode == .cloud && stale.registration == provider.audience && http.requests.count == 1)
        try await provider.loadModels()
        #expect(provider.reviewedModelIdentity == stale.model)
        main.approveRemoteOrderedPacket(stale)
        #expect(http.requests.count == 2 && main.agentChatTask == nil)
        main.submit()
        let preview = try #require(main.agentOrderedRemotePreview)
        main.approveRemoteOrderedPacket(preview)
        defer { main.agentChatTask?.cancel(); main.agentChatReview.resolve(false) }
        try await reviewLinked(main, space: space, resume: false)
        #expect(http.requests.count == 3 && space.records.isEmpty)
        let data = try #require(http.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let expected = String(decoding: try JSONEncoder().encode(goal), as: UTF8.self)
        #expect(json["model"] as? String == provider.selectedModel?.slug && json["store"] as? Bool == false)
        #expect((json["input"] as? [[String:String]]) == [["role":"user","content":expected]])
        let format = (json["text"] as? [String:Any])?["format"] as? [String:Any]
        #expect(format?["strict"] as? Bool == true)
        #expect(main.chat.exchanges.last?.answer.contains("ChatGPT получил только отдельно подтверждённую цель") == true)
    }
    @Test func unlinkedProposalIsRejectedBeforeAnyWriteOrReview() async throws {
        let http = NaturalGeminiTransport(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        let main = Client(gemini: provider)
        let root = URL.temporaryDirectory.appendingPathComponent("main-natural-unlinked-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try fixture(main, root: root)
        try provider.configure(key: "fixture-" + UUID().uuidString); provider.allowFree(true); main.chat.reset(to: provider)
        let wrong = #"[{"tool":"create_project","title":"Синтетическая керамика"},{"tool":"create_task","title":"Синтетический эскиз"}]"#
        http.resultText = String(decoding: try JSONEncoder().encode(["plan_json": wrong]), as: UTF8.self)
        main.chat.draft = "Создай проект Синтетическая керамика и разбей его на задачи"
        main.submit()
        let preview = try #require(main.agentOrderedRemotePreview)
        main.approveRemoteOrderedPacket(preview)
        let work = try #require(main.agentChatTask)
        defer { work.cancel(); main.agentChatReview.resolve(false); main.agentExistingReview.resolve(nil) }
        await work.value
        #expect(http.requests.count == 1 && main.agentChatTask == nil && main.agentChatReview.pending == nil)
        #expect(main.agentExistingReview.step == nil && space.records.isEmpty && space.projects(confidential: false).isEmpty)
        #expect(main.chat.exchanges.last?.answer.contains("не отдельные задачи") == true)
    }
}
