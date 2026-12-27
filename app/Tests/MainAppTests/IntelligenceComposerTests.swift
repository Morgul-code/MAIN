import Foundation
import MainDomain
import Testing
@testable import MainApp
@testable import MainCore

private actor ComposerOffline: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct IntelligenceComposerTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_LIVE"] == "1"))
    func liveNaturalComposer() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = Client()
        try await client.local.check()
        let space = try Workspace(directory: folder, keys: ProfileKeys(), server: ComposerOffline())
        client.workspace = space
        try space.setAgentPreferences(autoCreate: false, localContext: true)
        for priority in [Priority.low,.high] {
            var task = Draft(priority == .high ? "Передать макет" : "Убрать бумаги", kind: .task)
            task.sensitivity = .device
            task.priority = priority
            task.due = Schedule.day(Date(),plus: 1).addingTimeInterval(-90)
            let card = try space.propose(Mutation(.createTask,data:task))
            _ = try await space.confirm(card)
        }
        client.chat.draft = "Просмотри задачи на сегодня и давай выберем наиболее приоритетную"
        #expect(client.canSubmit)
        client.submit()
        await client.extraction?.value
        let last = try #require(client.chat.exchanges.last)
        print("LIVE COMPOSER",last.answer)
        #expect(last.localOperation && last.answer.hasPrefix("Передать макет"))
        #expect(client.local.telemetry.summaries.first?.totals.completed ?? 0 >= 3)
    }
}

extension IntelligenceComposerTests {
    @Test func currentDialogueAPIOnly() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = Client()
        let space = try Workspace(directory: folder, keys: ProfileKeys(), server: ComposerOffline())
        client.workspace = space
        let original = UUID()
        try client.chat.restorePlainSession(id: original, draft: "Сохрани", rows: [("Тема", "Обсуждение")])
        try client.performIntelligence(.save, question: "Сохрани", space: space, current: { true })
        #expect(space.history(for: client.chat, confidential: false).first?.id == original)
        let request = "Новое название «Трасса»"
        client.chat.draft = request
        try client.performIntelligence(.rename("Трасса"), question: request, space: space, current: { true })
        #expect(space.history(for: client.chat, confidential: false).first?.title == "Трасса")
        client.chat.draft = "Дальше"
        #expect(throws: Failure.self) {
            try client.performIntelligence(.newChat, question: "Дальше", space: space, current: { false })
        }
        try client.performIntelligence(.newChat, question: "Дальше", space: space, current: { true })
        #expect(client.chat.conversationID != original)
        #expect(client.chat.exchanges.isEmpty)
        #expect(space.history(for: client.chat, confidential: false).first?.title == "Трасса")
    }
}
