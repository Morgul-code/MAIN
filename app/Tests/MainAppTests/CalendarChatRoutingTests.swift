import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

@MainActor private final class CalendarNoNetwork: Transport {
    private(set) var requests = 0
    func fetch(_ request: URLRequest) async throws -> Reply { requests += 1; throw URLError(.unsupportedURL) }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests += 1; throw URLError(.unsupportedURL)
    }
}

private actor CalendarOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct CalendarChatRoutingTests {
    @Test func explicitAndIncompleteCalendarCommandsNeverReachProviderOrCreateTasks() throws {
        let network = CalendarNoNetwork(), provider = GeminiChatProvider(probe: GeminiProbe(http: network))
        let main = Client(gemini: provider)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("main-calendar-routing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let space = try Workspace(directory: dir, keys: ProfileKeys(), server: CalendarOfflineServer())
        main.workspace = space
        try provider.configure(key: "fixture-credential")
        main.chat.reset(to: provider)
        main.chat.draft = CalendarChatRequest.example
        #expect(main.canSubmit && Conversation.blocksRemote(main.chat.draft))
        main.submit()
        let proposal = try #require(main.calendarChatDraft)
        #expect(proposal.title == "тренировка" && proposal.end.timeIntervalSince(proposal.start) == 3600)
        #expect(main.locked && main.chat.exchanges.last?.localOperation == true)
        #expect(space.calendarSelection == nil && space.records.isEmpty && space.queue.isEmpty && !provider.confirmed && network.requests == 0)
        main.calendarChatDraft = nil
        main.chat.draft = "Добавь тренировку в календарь"
        #expect(main.canSubmit && Conversation.blocksRemote(main.chat.draft))
        main.submit()
        #expect(main.calendarChatDraft == nil && main.chat.exchanges.last?.answer.contains("ничего пока не записано") == true)
        #expect(space.records.isEmpty && network.requests == 0)
    }
}
