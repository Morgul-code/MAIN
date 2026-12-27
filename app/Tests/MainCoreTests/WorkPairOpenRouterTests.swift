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
    @Test func exactLaneProofRestoresHistoryWithoutNetworkAndRequiresSameFreeModel() async throws {
        let alpha = PairRouterMock(model: "fixture/alpha:free"), beta = PairRouterMock(model: "fixture/beta:free")
        func makePair(_ a: PairRouterMock, _ b: PairRouterMock) -> DualChatPair {
            var opened = 0
            return DualChatPair(factory: { selection in
                if selection == .openRouter {
                    opened += 1
                    return OpenRouterProvider(http: opened == 1 ? a : b)
                }
                return LocalProvider()
            })
        }
        let profile = UUID(), old = makePair(alpha, beta)
        try old.bindProfile(profile, archive: nil)
        #expect(old.left.choose(.openRouter) && old.right.choose(.openRouter))
        let key = "fixture-test-key-not-real"
        let proofA = Data(repeating: 3, count: 32), proofB = Data(repeating: 4, count: 32)
        try old.configureOpenRouter(.init(profile: profile, lane: "A", key: key, proof: proofA), lane: old.left)
        try old.configureOpenRouter(.init(profile: profile, lane: "B", key: key, proof: proofB), lane: old.right)
        let authority = try PairBudgetFixture()
        for lane in [old.left, old.right] {
            lane.bindOpenRouterDispatch { router in router.bindBudget(to: authority, contour: .engineering, module: .engineering) }
            try await lane.refreshOpenRouter()
        }
        try old.left.chooseOpenRouter(alpha.model); try old.right.chooseOpenRouter(beta.model)
        old.left.dialogue.draft = "Fixture unique left"
        let leftTask = try #require(try old.left.send()); await leftTask.value
        old.right.dialogue.draft = "Fixture unique right"
        let rightTask = try #require(try old.right.send()); await rightTask.value
        old.left.dialogue.draft = "Left retained draft"
        old.right.dialogue.draft = "Right retained draft"
        let checkpoint = try old.checkpoint(profile: profile)
        let bytes = try JSONEncoder().encode(checkpoint.archive)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains(key) && checkpoint.archive.geminiCount == 0 && checkpoint.archive.cloudBinding == nil)
        #expect(checkpoint.archive.left.sessions.first?.routerProof == proofA && checkpoint.archive.right.sessions.first?.routerProof == proofB)
        let archive = try JSONDecoder().decode(WorkPairArchive.self, from: bytes)
        #expect(archive.valid && archive.format == 2 && archive.cloudCount == 2)
        // Different navigation identity after restart; stable proofs are issued
        // by the same encrypted Workspace for the current identity.
        let newScope = UUID(), freshA = PairRouterMock(model: alpha.model), freshB = PairRouterMock(model: "fixture/retired-replacement:free")
        let reopened = makePair(freshA, freshB)
        try reopened.bindProfile(newScope, archive: archive)
        #expect(reopened.left.hasDeferredRouterHistory && reopened.right.hasDeferredRouterHistory)
        #expect(reopened.left.dialogue.exchanges.isEmpty && reopened.right.dialogue.draft.isEmpty)
        #expect(freshA.requests.isEmpty && freshB.requests.isEmpty)
        #expect(throws: Failure.identity) {
            try reopened.configureOpenRouter(.init(profile: profile, lane: "A", key: key, proof: proofA), lane: reopened.left)
        }
        #expect(throws: Failure.identity) {
            try reopened.configureOpenRouter(.init(profile: newScope, lane: "B", key: key, proof: proofB), lane: reopened.left)
        }
        #expect(throws: Failure.identity) {
            try reopened.configureOpenRouter(.init(profile: newScope, lane: "A", key: "different-fixture-key", proof: proofB), lane: reopened.left)
        }
        #expect(throws: Failure.identity) { try reopened.left.configureOpenRouter(key) }
        #expect(reopened.left.hasDeferredRouterHistory && !reopened.left.dialogue.hasDraft)
        #expect((try reopened.checkpoint(profile: newScope)).archive.left.sessions == archive.left.sessions)
        try reopened.configureOpenRouter(.init(profile: newScope, lane: "A", key: key, proof: proofA), lane: reopened.left)
        #expect(reopened.left.dialogue.draft == "Left retained draft")
        #expect(reopened.left.dialogue.transcript.contains("Fixture unique left") && !reopened.left.dialogue.transcript.contains("Fixture unique right"))
        #expect(!reopened.left.canDispatch && reopened.left.preferredRouterModelID == alpha.model)
        #expect(reopened.right.dialogue.exchanges.isEmpty && reopened.right.hasDeferredRouterHistory)
        #expect(freshA.requests.isEmpty && freshB.requests.isEmpty)
        // Removing Gemini histories must not change either router archive.
        let nongemini = try reopened.checkpoint(profile: newScope, excludingGemini: true).archive
        #expect(nongemini.left.sessions.count == 1 && nongemini.right.sessions.count == 1)
        try reopened.configureOpenRouter(.init(profile: newScope, lane: "B", key: key, proof: proofB), lane: reopened.right)
        #expect(reopened.right.dialogue.draft == "Right retained draft")
        #expect(freshA.requests.isEmpty && freshB.requests.isEmpty)
        for lane in [reopened.left, reopened.right] {
            lane.bindOpenRouterDispatch { router in router.bindBudget(to: authority, contour: .engineering, module: .engineering) }
            try await lane.refreshOpenRouter()
        }
        #expect(reopened.left.canDispatch && reopened.left.openRouter?.selectedModelID == alpha.model)
        #expect(!reopened.right.canDispatch && reopened.right.preferredRouterModelID == beta.model)
        #expect(throws: Failure.budget) { try reopened.right.send() }
        #expect(freshB.requests.count == 2)
        let sent = try #require(try reopened.left.send()); await sent.value
        let body = String(decoding: try #require(freshA.requests.last?.httpBody), as: UTF8.self)
        #expect(body.contains("Fixture unique left") && !body.contains("Fixture unique right"))
        let removed = try reopened.checkpoint(profile: newScope, removing: reopened.left).archive
        #expect(removed.left.sessions.isEmpty && removed.right.sessions.count == 1)
        reopened.left.resetOpenRouter()
        #expect(reopened.right.dialogue.transcript.contains("Fixture unique right"))
    }

    @Test func versionOneArchivesMigrateAndRejectRouterPayloadInOldFormat() throws {
        let old = WorkPairArchive(saved: Date(), left: .init(selected: .compact, sessions: [
            .init(model: .compact, id: UUID(), draft: "old fixture", rows: [])
        ]), right: .init(selected: .geminiLite, sessions: []), cloudBinding: nil)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        object["format"] = 1
        let migrated = try JSONDecoder().decode(WorkPairArchive.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(migrated.format == 2 && migrated.sameContent(as: old))
        let roundtrip = try JSONDecoder().decode(WorkPairArchive.self, from: JSONEncoder().encode(migrated))
        #expect(roundtrip == migrated)
        let router = WorkPairArchive(saved: Date(), left: .init(selected: .openRouter, sessions: [
            .init(model: .openRouter, id: UUID(), draft: "router fixture", rows: [],
                  routerModelID: "fixture/alpha:free", routerProof: Data(repeating: 5, count: 32))
        ]), right: .init(selected: .compact, sessions: []), cloudBinding: nil)
        #expect(router.valid)
        var tampered = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(router)) as? [String: Any])
        tampered["format"] = 1
        #expect(throws: Failure.storage) { try JSONDecoder().decode(WorkPairArchive.self, from: JSONSerialization.data(withJSONObject: tampered)) }
        let paid = WorkPairArchive.Session(model: .openRouter, id: UUID(), draft: "fixture", rows: [],
            routerModelID: "fixture/alpha", routerProof: Data(repeating: 5, count: 32))
        let wrongProvider = WorkPairArchive.Session(model: .geminiLite, id: UUID(), draft: "fixture", rows: [],
            routerModelID: "fixture/alpha:free", routerProof: Data(repeating: 5, count: 32))
        #expect(!paid.valid && !wrongProvider.valid)
    }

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
