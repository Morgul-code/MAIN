import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

private actor SearchControllerOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}
@MainActor private final class SearchControllerFixture: PublicWebSearchTransport {
    var calls = 0
    func fetch(_ request: URLRequest) async throws -> PublicWebSearchReply {
        calls += 1
        return .init(status: 200, body: Data(#"{"query":"NASA Webb overview","results":[{"title":"Synthetic Webb report","url":"https://science.nasa.gov/mission/webb/","content":"Synthetic public evidence."}],"usage":{"credits":1}}"#.utf8))
    }
}
@MainActor struct PublicWebSearchControllerTests {
    @Test func reviewSearchSelectAndStageOnlyInSameNormalChat() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = Client(), fixture = SearchControllerFixture()
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: SearchControllerOfflineServer())
        main.workspace = space
        main.openLibrary(.integrations)
        let controller = PublicWebSearchController(main: main, space: space, transport: fixture)
        controller.query = "NASA Webb overview"
        controller.prepare()
        #expect(controller.preview != nil && fixture.calls == 0)
        #expect(main.chat.draft.isEmpty && main.chat.exchanges.isEmpty)
        await controller.perform(ownerConfirmedExactQuery: true)
        #expect(fixture.calls == 1 && controller.result?.sources.count == 1 && controller.selected.isEmpty)
        #expect(main.chat.draft.isEmpty && main.chat.exchanges.isEmpty)
        controller.selectAll()
        #expect(controller.canStage && controller.canCopy)
        main.chat.draft = "Сохранить мой существующий черновик"
        #expect(!controller.canStage)
        #expect(throws: PublicWebSearchIssue.stale) { try controller.stageInComposer() }
        #expect(main.chat.draft == "Сохранить мой существующий черновик")
        main.chat.draft = ""
        #expect(try controller.stageInComposer())
        #expect(main.chat.draft.contains("Synthetic public evidence.") && main.chat.exchanges.isEmpty && !main.libraryOpen)
        #expect(fixture.calls == 1 && space.records.isEmpty)
    }

    @Test func noApprovalAndChangedChatNeverDispatch() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = Client(), fixture = SearchControllerFixture()
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: SearchControllerOfflineServer())
        main.workspace = space
        let controller = PublicWebSearchController(main: main, space: space, transport: fixture)
        controller.query = "NASA Webb overview"
        controller.prepare()
        await controller.perform(ownerConfirmedExactQuery: false)
        #expect(fixture.calls == 0 && controller.result == nil)
        controller.prepare()
        main.chat.reset()
        await controller.perform(ownerConfirmedExactQuery: true)
        #expect(fixture.calls == 0 && controller.result == nil)
        #expect(try space.publicWebSearchUsage(confidential: false).attempts30d == 0)
    }
}
