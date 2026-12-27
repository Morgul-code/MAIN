import Foundation
import Testing
@testable import MainApp
@testable import MainCore

@MainActor private final class RouteAdvisorLocalMock: Transport {
    var requests: [URLRequest] = []
    var unavailable = false
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        guard !unavailable, request.url?.path == "/api/tags" else { throw Failure.offline }
        let body = try JSONSerialization.data(withJSONObject: [
            "models": [["name": LocalProvider.Model.compact.rawValue,
                        "digest": LocalProvider.Model.compact.digest]]
        ])
        return .init(status: 200, body: body)
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request); throw Failure.denied
    }
}

@MainActor struct ModelRoutingClientTests {
    @Test func explicitSelectionRechecksAndNeverDiscardsDraftOrGenerates() async throws {
        let mock = RouteAdvisorLocalMock()
        let local = LocalProvider(endpoint: LocalProvider.origin, http: mock)
        let main = Client(local: local)
        try await local.check()
        let plan = ModelRoutePlan(contour: .personal, workload: .conversation, complexity: .simple,
            permitCloudRecommendation: true, forceLocal: false, inputTokens: 2000, outputTokens: 512)
        main.confidential = true
        let result = main.previewModelRoute(plan)
        #expect(result.cloudStatus == .localOnly)
        let id = try #require(result.item?.candidate.id)
        #expect(mock.requests.count == 1)
        main.chat.draft = "Синтетический несохранённый черновик"
        #expect(throws: Failure.denied) { try main.applyModelRoute(plan, expected: id) }
        #expect(main.chat.draft == "Синтетический несохранённый черновик" && mock.requests.count == 1)
        main.chat.draft = ""
        try main.applyModelRoute(plan, expected: id)
        #expect(main.mode == .local && main.chat.exchanges.isEmpty && mock.requests.count == 1)
        mock.unavailable = true
        await #expect(throws: Failure.localMissing) { try await local.check() }
        #expect(throws: Failure.denied) { try main.applyModelRoute(plan, expected: id) }
        #expect(main.mode == .local && mock.requests.count == 2)
    }
}
