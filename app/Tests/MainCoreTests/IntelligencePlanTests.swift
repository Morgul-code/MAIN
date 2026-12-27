import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor EvaluationOffline: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

/// Manual, opt-in acceptance. No implicit retries, provider fallback or external
/// search. Never open the account owner's workspace, chats or other records.
@MainActor struct IntelligencePlanTests {
    private let env = ProcessInfo.processInfo.environment

    private func provider() async throws -> IntelligenceProvider {
        if env["MAIN_M9_MODEL"] == "local" {
            return .init(local: LocalProvider(), registry: nil)
        }
        guard let directory = env["MAIN_M9_ACCOUNT_DIRECTORY"] else { throw Failure.denied }
        let namespace = ProfileNamespace(directory: URL(fileURLWithPath: directory, isDirectory: true))
        let adapter: any DescribedModelProvider
        let registry: ModelProviderRegistry
        switch env["MAIN_M9_MODEL"] {
        case "included-plan":
            let plan = PlanProvider(scopedService: namespace.accountService)
            try plan.restore()
            guard plan.permitted else { throw Failure.scope }
            plan.allowIncludedUsage(true)
            try await plan.loadModels()
            registry = .init(adapters: [plan])
            adapter = plan
        case "confirmed-free-no-billing":
            guard let key = try GeminiKeychain(namespace: namespace).load() else { throw Failure.denied }
            let gemini = GeminiChatProvider()
            try gemini.configure(key: key)
            gemini.choose(.lite)
            gemini.allowFree(true)
            registry = .init(adapters: [gemini])
            adapter = gemini
        default: throw Failure.denied
        }
        guard let descriptor = adapter.modelDescriptor, descriptor.ready else { throw Failure.unsupported }
        print("M9 adapter", descriptor.id.provider, descriptor.id.model)
        return try IntelligenceProvider(reviewed: adapter, registry: registry) { packet in
            // All prompts and rows below are disposable fixtures. The only other
            // permitted data is the separately authorized public search response.
            packet.payload.utf8.count <= 11000 && adapter.modelDescriptor == descriptor
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_ACCEPTANCE"] == "1"))
    func liveSynthetic() async throws {
        let binding = try await provider()
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys()
        let space = try Workspace(directory: root, keys: keys, server: EvaluationOffline())
        try space.setAgentPreferences(autoCreate: false, localContext: true)
        let now = Date()
        for (i,title) in ["Покрасить раму","Сдать прототип","Проверить фильтр"].enumerated() {
            var task = Draft(title, kind: .task)
            task.sensitivity = .device
            task.priority = i == 0 ? .low : .high
            task.due = Schedule.day(now, plus: i == 2 ? 2 : 1).addingTimeInterval(i == 0 ? -600 : -120)
            let approval = try space.propose(Mutation(.createTask, data: task))
            _ = try await space.confirm(approval)
        }
        let id = try #require(UUID(uuidString: "84BEE2C8-1CE5-46FF-927D-23C146A4579F"))
        let allowed = env["MAIN_M9_APPROVED_PUBLIC_QUERY"]
        var sent = false
        let search = IntelligenceSearch { approval in
            print("M9 proposed",approval.query.text)
            guard !sent, approval.mode == .keyless, approval.destination == id,
                  allowed == approval.query.text else { return false }
            sent = true
            return true
        }
        let agent = Intelligence(space: space, provider: binding, chatID: id, search: search, current: { true })
        let start = Date()
        if self.env["MAIN_M9_WEB_ONLY"] != "1" {
            let goal = "Остались силы только на одно из сегодняшних дел. Какое выбрать по приоритету? Обоснуй по данным списка."
            let result = try await agent.respond(goal)
            print("M9 tasks",result?.trace ?? [],result?.text ?? "chat", Date().timeIntervalSince(start))
            #expect(result?.text.hasPrefix("Сдать прототип") == true && result?.verified == true)
            let reopened = try Workspace(directory: root, keys: keys, server: EvaluationOffline())
            let saved = try reopened.intelligenceState()
            print("M9 persisted",saved.attempts?.map(\.outcome) ?? [])
            #expect(saved.jobs.isEmpty && saved.attempts?.first?.rowCount ?? 0 >= 2)
            let again = Intelligence(space: reopened, provider: binding, chatID: id, search: search, current: { true })
            let followup = try await again.respond("А если на этот раз выбрать дело с наименьшим приоритетом?", previous: goal)
            print("M9 followup", followup?.trace ?? [],followup?.text ?? "chat")
            #expect(followup?.verified == true && followup?.text.hasPrefix("Покрасить раму") == true)
        }
        if self.env["MAIN_M9_EXTENDED"] == "1" {
            let another = try Workspace(directory: root, keys: keys, server: EvaluationOffline())
            let interrupted = Intelligence(space: another, provider: binding, chatID: id, search: search,
                current: { (try? another.intelligenceState().jobs.isEmpty) == true })
            do {
                _ = try await interrupted.respond("Какое дело в моём списке придётся сдавать позже остальных? Нужен один ответ.")
                Issue.record("No interruptible tool invocation")
            } catch Failure.denied { /* simulate closing the app just after the durable read checkpoint */ }
            let fresh = try Workspace(directory: root, keys: keys, server: EvaluationOffline())
            print("M9 checkpoint",try fresh.intelligenceState().jobs.last?.history ?? [])
            let next = Intelligence(space: fresh, provider: binding, chatID: id, search: search, current: { true })
            let resumed = try await next.respond("Закончи, пожалуйста, поручение, которое прервалось в прошлый раз.")
            print("M9 resumed",resumed?.trace ?? [],resumed?.text ?? "chat")
            #expect(resumed?.trace.first == "resume" && resumed?.verified == true &&
                    resumed?.text.hasPrefix("Проверить фильтр") == true)
            #expect(try fresh.intelligenceState().jobs.isEmpty)

            let tutor = Intelligence(space: fresh, provider: binding, chatID: UUID(), search: search, current: { true })
            let lesson = try await tutor.respond("Хочу потренироваться на замыканиях в JavaScript. Можно небольшой пример для самостоятельного решения?")
            print("M9 lesson",lesson?.trace ?? [])
            if let pending = try fresh.intelligenceState().study?.pending {
                #expect(pending.topic == "closures")
                _ = try await tutor.respond("0 0", exercise: pending.id)
                let other = try Workspace(directory: root, keys: keys, server: EvaluationOffline())
                let continuation = Intelligence(space: other, provider: binding, chatID: UUID(), search: search, current: { true })
                let practice = try await continuation.respond("Давай ещё потренируем именно то, в чём я ошибся на прошлом занятии.")
                print("M9 lesson resumed",practice?.trace ?? [],practice?.text ?? "chat")
                let study = try other.intelligenceState().study
                #expect(study?.pending?.topic == pending.topic && study?.pending?.variant != pending.variant)
                #expect(study?.skills[pending.topic]?.history.last?.correct == false)
                #expect(other.projects(confidential: false).isEmpty)
            } else { Issue.record("No exercise") }
        }
        if self.env["MAIN_M9_TRY_WEB"] == "1" {
            let web = try Workspace(directory: root, keys: keys, server: EvaluationOffline())
            let webAgent = Intelligence(space: web, provider: binding, chatID: id, search: search, current: { true })
            let query = "Найди в интернете подтверждение с первоисточником и объясни очерёдность микрозадач. Точная публичная строка поиска — «MDN JavaScript Promise then microtask queue»."
            let response = try await webAgent.respond(query)
            print("M9 web", response?.trace ?? [],response?.text ?? "chat")
            #expect(sent && response?.verified == true && response?.text.contains("https://") == true)
        }
        let usage = (binding.adapter as? PlanProvider)?.telemetry ?? (binding.adapter as? GeminiChatProvider)?.telemetry ?? (binding.adapter as? LocalProvider)?.telemetry
        print("M9 elapsed",Date().timeIntervalSince(start),"tokens",usage?.summaries.first?.totals.totalTokens ?? -1)
    }
}

extension IntelligencePlanTests {
    /// Added after the final routing changes. Do not use as tuning examples.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_TRANSFER"] == "1"))
    func transfer() async throws {
        let binding = try await provider()
        for (index,question) in [
            "Сочини пару строк для открытки на день рождения соседа.",
            "Нужна практика с async/await на JS. Хочу сначала сам разобраться, в каком порядке появятся сообщения.",
            "Сверься со списком проектов. Если он для тебя закрыт, подскажи хотя бы какое моё дело истекает раньше прочих.",
            "Хочу начать отдельную переписку, сохранив возможность вернуться сюда."
        ].enumerated() {
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let space = try Workspace(directory: root, keys: ProfileKeys(), server: EvaluationOffline())
            try space.setAgentPreferences(autoCreate: false, localContext: true)
            let now = Date()
            for (i,title) in ["Печать буклета","Проверка троса"].enumerated() {
                var item = Draft(title,kind: .task)
                item.sensitivity = .device
                item.due = Schedule.day(now,plus: 1).addingTimeInterval(i == 0 ? -120 : -450)
                let approval = try space.propose(Mutation(.createTask,data:item))
                _ = try await space.confirm(approval)
            }
            let agent = Intelligence(space: space, provider: binding, chatID: UUID(),
                                     search: .init { _ in false }, appActions: true, current: { true })
            let start = Date()
            let result = try await agent.respond(question)
            print("TRANSFER",index,result?.trace ?? ["ordinary"],result?.text.prefix(96) ?? "",Date().timeIntervalSince(start))
            switch index {
            case 0: #expect(result == nil)
            case 1:
                let progress = try space.intelligenceState().study
                #expect(progress?.pending?.topic == "await" && result?.exercise != nil)
            case 2:
                #expect(result?.trace.first == "read_projects" && result?.verified == true &&
                        result?.text.hasPrefix("Проверка троса") == true)
            default: #expect(result?.request == .newChat)
            }
            #expect(space.projects(confidential: false).isEmpty)
        }
        let usage = (binding.adapter as? PlanProvider)?.telemetry ?? (binding.adapter as? LocalProvider)?.telemetry
        print("TRANSFER tokens",usage?.summaries.first?.totals.totalTokens ?? -1)
    }
}
