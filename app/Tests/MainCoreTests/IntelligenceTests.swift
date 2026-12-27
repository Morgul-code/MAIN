import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor M9Offline: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct IntelligenceTests {
    private func seed(_ folder: URL, _ keys: ProfileKeys, swap: Bool) async throws -> Workspace {
        let space = try Workspace(directory: folder, keys: keys, server: M9Offline())
        try space.setAgentPreferences(autoCreate: false, localContext: true)
        let now = Date()
        for (i,title) in ["Проверить накладную","Отнести договор"].enumerated() {
            var d = Draft(title,kind: .task)
            d.observed = now; d.category = .projects; d.sensitivity = .device
            d.priority = (i == 0) == swap ? .high : .low
            d.due = Schedule.day(now,plus: 1).addingTimeInterval(-120)
            let card = try space.propose(Mutation(.createTask,data:d),now:now)
            _ = try await space.confirm(card,now:now)
        }
        return space
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_M9_LIVE"] == "1"))
    func livePriority() async throws {
        for swap in [false,true] {
            let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let space = try await seed(folder, ProfileKeys(), swap: swap)
            let local = LocalProvider()
            let agent = Intelligence(space: space, local: local, chatID: UUID(), current: { true })
            let start = Date()
            let reply = try #require(try await agent.respond("Просмотри задачи на сегодня и давай выберем наиболее приоритетную"))
            print("LIVE P0",swap,reply.trace,reply.text,Date().timeIntervalSince(start),local.telemetry.summaries.first?.totals.totalTokens ?? -1)
            #expect(reply.verified && reply.trace.last == "accept")
            #expect(reply.text.hasPrefix(swap ? "Проверить накладную" : "Отнести договор"))
        }
    }
}
