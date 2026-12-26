import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class PairRouterMock: Transport {
    let model: String
    var requests: [URLRequest] = []
    init(model: String) { self.model = model }
    private func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private func entry(_ id: String, _ cost: String = "0") -> [String: Any] {
        ["id": id, "name": id, "context_length": 32768,
         "pricing": ["prompt": cost, "completion": cost]]
    }
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let object: [String: Any] = request.url?.path.hasSuffix("/key") == true ?
            ["data": ["label": "fixture"]] :
            ["data": [entry("openrouter/free"), entry(model), entry("fixture/paid:free", "1")]]
        return .init(status: 200, body: try data(object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        let frames: [[String: Any]] = [
            ["model": model, "choices": [["index": 0, "delta": ["content": "Fixture reply "+model]]]],
            ["model": model, "choices": [["index": 0, "finish_reason": "stop", "delta": [:]]]],
            ["choices": [], "usage": ["prompt_tokens": 2, "completion_tokens": 1, "total_tokens": 3, "cost": 0]]
        ]
        for frame in frames {
            if try read("data: "+String(decoding: try data(frame), as: UTF8.self)) { return }
        }
        _ = try read("data: [DONE]")
    }
}

@MainActor private final class PairBudgetFixture: ModelBudgetAuthority {
    var state = ModelBudgetState()
    init() throws {
        try state.setPolicy(.init(cloudEnabled: true, limits: state.engineering.limits), contour: .engineering)
    }
    func reserveModelCall(estimate: ModelUsageEstimate, module: ModelUsageModule,
                          contour: IntelligenceContour) throws -> ModelBudgetTicket {
        try state.reserve(estimate: estimate, module: module, contour: contour)
    }
    func finishModelCall(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                         unexpectedBilling: Bool) throws {
        try state.finish(ticket: ticket, usage: usage, unexpectedBilling: unexpectedBilling)
    }
}

@MainActor struct WorkPairOpenRouterTests {
    @Test func laneSpecificRouterSessionAndVerifiedModelOnly() async throws {
        let a = PairRouterMock(model: "fixture/alpha:free")
        let b = PairRouterMock(model: "fixture/beta:free")
        var opened = 0
        let pair = DualChatPair(factory: { selection in
            if selection == .openRouter {
                opened += 1
                return OpenRouterProvider(http: opened == 1 ? a : b)
            }
            return LocalProvider()
        })
        let profile = UUID()
        try pair.bindProfile(profile, archive: nil)
        #expect(pair.left.choose(.openRouter))
        #expect(pair.right.choose(.openRouter))
        pair.left.dialogue.draft = "Fixture A"
        try pair.left.configureOpenRouter("fixture-key-not-real")
        #expect(pair.left.dialogue.draft == "Fixture A")
        try pair.right.configureOpenRouter("fixture-key-not-real")
        let left = try #require(pair.left.openRouter), right = try #require(pair.right.openRouter)
        #expect(left !== right && left.sessionID != right.sessionID)
        #expect(a.requests.isEmpty && b.requests.isEmpty)
        try await pair.left.refreshOpenRouter()
        try await pair.right.refreshOpenRouter()
        #expect(a.requests.count == 2 && b.requests.count == 2)
        #expect(throws: Failure.denied) { try pair.left.chooseOpenRouter("fixture/alpha:free") }
        pair.left.dialogue.draft = ""
        #expect(throws: Failure.unsupported) { try pair.left.chooseOpenRouter("fixture/paid:free") }
        try pair.left.chooseOpenRouter("fixture/alpha:free")
        try pair.right.chooseOpenRouter("fixture/beta:free")
        pair.left.dialogue.draft = "Fixture question A"
        #expect(throws: Failure.budget) { try pair.left.send() }
        #expect(!pair.left.canDispatch && a.requests.count == 2)
        var authorized = 0
        let authority = try PairBudgetFixture()
        pair.left.bindOpenRouterDispatch { router in
            #expect(router === left)
            router.bindBudget(to: authority, contour: .engineering, module: .engineering)
            authorized += 1
        }
        pair.right.bindOpenRouterDispatch { router in
            #expect(router === right)
            router.bindBudget(to: authority, contour: .engineering, module: .engineering)
            authorized += 1
        }
        let first = try #require(try pair.left.send())
        await first.value
        #expect(pair.left.dialogue.exchanges.last?.state == .complete, "left: \(String(describing: pair.left.dialogue.exchanges.last?.state)), \(left.lastIssue ?? "no issue")")
        #expect(b.requests.count == 2)
        pair.right.dialogue.draft = "Fixture question B"
        let second = try #require(try pair.right.send())
        await second.value
        #expect(pair.right.dialogue.exchanges.last?.state == .complete, "right: \(String(describing: pair.right.dialogue.exchanges.last?.state)), \(right.lastIssue ?? "no issue")")
        #expect(authorized == 2)
        let bytes = try #require(b.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let body = String(decoding: bytes, as: UTF8.self)
        #expect(json["model"] as? String == "fixture/beta:free")
        #expect(!body.contains("Fixture question A") && !body.contains("fixture-key-not-real"))
        #expect(throws: Failure.denied) { try pair.left.chooseOpenRouter("openrouter/free") }
        let item = try #require(pair.left.dialogue.exchanges.last)
        try pair.transfer(from: pair.left, answerID: item.id)
        #expect(pair.right.dialogue.draft.contains("Fixture reply"))
        #expect(a.requests.count == 3 && b.requests.count == 3)
        let archive = try pair.checkpoint(profile: profile)
        #expect(archive.archive.left.sessions.isEmpty && archive.archive.right.sessions.isEmpty && archive.omitted >= 3)
        #expect(pair.left.choose(.compact))
        #expect(pair.left.choose(.openRouter))
        #expect(pair.left.dialogue.exchanges.last?.prompt == "Fixture question A")
        pair.left.resetOpenRouter()
        #expect(!left.hasKey && pair.left.dialogue.exchanges.isEmpty && right.hasKey)
        pair.invalidateProfile()
        #expect(!right.hasKey && !pair.left.openRouterDispatchBound && !pair.right.openRouterDispatchBound)
    }
}
