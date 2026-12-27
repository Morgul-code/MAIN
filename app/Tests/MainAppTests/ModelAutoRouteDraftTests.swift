import Foundation
import MainDomain
import Testing
@testable import MainApp
@testable import MainCore

@MainActor private final class AutoRouteMockTransport: Transport {
    var requests: [URLRequest] = []
    var localUnavailable = false
    func fetch(_ req: URLRequest) async throws -> Reply {
        requests.append(req)
        let object: [String: Any]
        switch req.url?.path {
        case "/api/tags":
            if localUnavailable { throw Failure.offline }
            object = ["models": [["name": LocalProvider.Model.compact.rawValue,
                                   "digest": LocalProvider.Model.compact.digest]]]
        case "/api/v1/key": object = ["data": ["label": "fixture"]]
        case "/api/v1/models":
            object = ["data": [["id": "test/model:free", "name": "Fixture", "context_length": 32768,
                                "pricing": ["prompt": "0", "completion": "0"]]]]
        default: throw Failure.denied
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request); throw Failure.denied
    }
}

private actor AutoRouteOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct ModelAutoRouteDraftTests {
    @Test func exactOwnerDraftRequiresOptInAndSameEmptyConversation() async throws {
        let mock = AutoRouteMockTransport(), local = LocalProvider(endpoint: LocalProvider.origin, http: mock)
        let main = Client(local: local)
        try await local.check()
        let text = "  2 + 2  "
        let optIn = AutoRouteOptIn(enabled: true)
        #expect(throws: Failure.denied) { _ = try main.prepareAutoRoutedDraft(text, optIn: .init()) }
        let review = try main.prepareAutoRoutedDraft(text, optIn: optIn)
        #expect(review.suggestion.recommendation.item?.candidate.isLocal == true)
        #expect(throws: Failure.denied) { try main.stageAutoRoutedDraft("2 + 2", optIn: optIn, reviewed: review) }
        #expect(main.chat.draft.isEmpty)
        main.chat.draft = "Существующий черновик"
        #expect(throws: Failure.denied) { try main.stageAutoRoutedDraft(text, optIn: optIn, reviewed: review) }
        #expect(main.chat.draft == "Существующий черновик")
        main.chat.draft = ""
        main.chat.reset()
        #expect(throws: Failure.denied) { try main.stageAutoRoutedDraft(text, optIn: optIn, reviewed: review) }
        let fresh = try main.prepareAutoRoutedDraft(text, optIn: optIn)
        try main.stageAutoRoutedDraft(text, optIn: optIn, reviewed: fresh)
        #expect(main.chat.draft == text && main.chat.exchanges.isEmpty && main.mode == .local)
        #expect(mock.requests.count == 1)
    }

    @Test func confirmedFreeCloudSelectionStagesButNeverSendsAndRevocationIsRechecked() async throws {
        let localHTTP = AutoRouteMockTransport(), cloudHTTP = AutoRouteMockTransport()
        let local = LocalProvider(endpoint: LocalProvider.origin, http: localHTTP)
        let cloud = OpenRouterProvider(http: cloudHTTP)
        let main = Client(local: local, openRouter: cloud)
        let root = URL.temporaryDirectory.appendingPathComponent("main-route-draft-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        main.workspace = try Workspace(directory: root, keys: ProfileKeys(), server: AutoRouteOfflineServer())
        try await local.check()
        try cloud.configure(key: "synthetic-route-token")
        try await cloud.refreshCatalog(); try cloud.choose("test/model:free")
        let optIn = AutoRouteOptIn(enabled: true, ownerAllowsNonPersonalFreeCloud: true)
        let text = "Спроектируй архитектуру RabbitMQ"
        let review = try main.prepareAutoRoutedDraft(text, optIn: optIn)
        #expect(review.suggestion.recommendation.item?.candidate.isLocal == false)
        main.confidential = true
        #expect(throws: Failure.denied) { try main.stageAutoRoutedDraft(text, optIn: optIn, reviewed: review) }
        #expect(main.chat.draft.isEmpty)
        main.confidential = false
        #expect(throws: Failure.denied) {
            try main.stageAutoRoutedDraft(text, optIn: .init(enabled: true), reviewed: review)
        }
        // The same model in a different credential session still invalidates
        // the prior exact review; no automatic continuation under a new key.
        try cloud.configure(key: "synthetic-second-route-token")
        try await cloud.refreshCatalog(); try cloud.choose("test/model:free")
        #expect(throws: Failure.denied) { try main.stageAutoRoutedDraft(text, optIn: optIn, reviewed: review) }
        let fresh = try main.prepareAutoRoutedDraft(text, optIn: optIn)
        try main.stageAutoRoutedDraft(text, optIn: optIn, reviewed: fresh)
        #expect(main.mode == .openrouter && main.chat.draft == text && main.chat.exchanges.isEmpty)
        #expect(cloudHTTP.requests.map { $0.url?.path } == ["/api/v1/key", "/api/v1/models", "/api/v1/key", "/api/v1/models"])
        #expect(cloud.usage.requests == 0 && localHTTP.requests.count == 1)
    }
}
