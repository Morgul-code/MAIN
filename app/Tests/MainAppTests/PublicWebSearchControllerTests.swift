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
@MainActor private final class ExaControllerFixture: PublicWebSearchTransport {
    var requests: [URLRequest] = []
    func fetch(_ request: URLRequest) async throws -> PublicWebSearchReply {
        requests.append(request)
        return .init(status: 200, body: Data(#"{"results":[{"title":"Synthetic cache","url":"https://science.nasa.gov/mission/webb/","highlights":["Synthetic Exa cached evidence."]}],"costDollars":{"total":0.004}}"#.utf8))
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

    @Test func exaOptInModeChangeRevokesOldPreviewAndDraftHandoff() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = Client(), fixture = ExaControllerFixture()
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: SearchControllerOfflineServer())
        main.workspace = space
        main.openLibrary(.integrations)
        let controller = PublicWebSearchController(main: main, space: space, transport: fixture)
        controller.query = "NASA Webb overview"
        controller.prepare()
        #expect(controller.preview != nil)
        controller.mode = .exaStarterKey
        #expect(controller.preview == nil && !controller.confirmedFree)
        let exa = try PublicWebSearchCredential(key: "synthetic-exa-key-not-live", mode: .exaStarterKey, confirmedFreeNoPayment: true)
        controller.prepare(authorizedCredential: exa)
        #expect(controller.preview == nil && fixture.requests.isEmpty)
        controller.confirmedFree = true
        controller.prepare(authorizedCredential: exa)
        #expect(controller.preview?.mode == .exaStarterKey && fixture.requests.isEmpty)
        await controller.perform(ownerConfirmedExactQuery: true)
        #expect(fixture.requests.count == 1 && controller.result?.service == .exa)
        let request = try #require(fixture.requests.first)
        #expect(request.url?.absoluteString == "https://api.exa.ai/search")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "synthetic-exa-key-not-live")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(main.chat.draft.isEmpty && main.chat.exchanges.isEmpty)
        controller.selectAll()
        #expect(try controller.stageInComposer())
        #expect(main.chat.draft.contains("Synthetic Exa cached evidence.") && main.chat.draft.contains("кэша"))
        #expect(main.chat.exchanges.isEmpty && fixture.requests.count == 1)
        controller.mode = .researcherKey
        #expect(!controller.confirmedFree && controller.result == nil && controller.selected.isEmpty)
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
