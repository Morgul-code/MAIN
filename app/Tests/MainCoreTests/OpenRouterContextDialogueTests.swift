import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class ContextDialogueMock: Transport {
    var requests: [URLRequest] = []
    var answer = "SYNTHETIC_OLD_REPLY"
    func fetch(_ req: URLRequest) async throws -> Reply {
        requests.append(req)
        let json: [String: Any]
        switch req.url?.path {
        case "/api/v1/key": json = ["data": ["label": "synthetic"]]
        case "/api/v1/models":
            json = ["data": [["id": "test/model:free", "name": "Fixture", "context_length": 32768,
                              "pricing": ["prompt": "0", "completion": "0"]]]]
        default: throw Failure.denied
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: json))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request)
        let content = try JSONSerialization.data(withJSONObject: ["model": "test/model:free",
            "choices": [["index": 0, "delta": ["content": answer]]]])
        for line in ["data: " + String(decoding: content, as: UTF8.self),
                     #"data: {"model":"test/model:free","choices":[{"index":0,"finish_reason":"stop","delta":{}}]}"#,
                     "data: [DONE]"] {
            if try read(line) { return }
        }
    }
}

@MainActor private final class ContextDialogueBudget: ModelBudgetAuthority {
    var state = ModelBudgetState()
    func reserveModelCall(estimate: ModelUsageEstimate, module: ModelUsageModule,
                          contour: IntelligenceContour) throws -> ModelBudgetTicket {
        try state.reserve(estimate: estimate, module: module, contour: contour)
    }
    func finishModelCall(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                         unexpectedBilling: Bool) throws {
        try state.finish(ticket: ticket, usage: usage, unexpectedBilling: unexpectedBilling)
    }
}

@MainActor struct OpenRouterContextDialogueTests {
    @Test func dialogueNeverAttachesLocalReceiptOrSkipsRecentLargePair() async throws {
        let http = ContextDialogueMock(), provider = OpenRouterProvider(http: http)
        provider.bindBudget(to: ContextDialogueBudget())
        try provider.configure(key: "synthetic-provider-key")
        try await provider.refreshCatalog(); try provider.choose("test/model:free")
        let dialogue = Dialogue(provider)
        dialogue.draft = "OLD_ORDINARY"
        let first = try #require(dialogue.send()); await first.value
        #expect(dialogue.exchanges.last?.state == .complete)

        dialogue.localReply("PRIVATE_LOCAL_QUERY", "PRIVATE_LOCAL_RECEIPT")
        // A large newest ordinary answer must be removed together with all
        // earlier pairs, never cause old small history to be reinserted.
        http.answer = "LARGE_ORDINARY_" + String(repeating: "z", count: 12_500)
        dialogue.draft = "NEW_ORDINARY"
        let second = try #require(dialogue.send()); await second.value
        #expect(dialogue.exchanges.last?.state == .complete)
        http.answer = "OK"
        dialogue.draft = "LATEST_OWNER_INPUT"
        let third = try #require(dialogue.send()); await third.value
        let bytes = try #require(http.requests.last?.httpBody)
        let wire = String(decoding: bytes, as: UTF8.self)
        #expect(wire.contains("LATEST_OWNER_INPUT"))
        #expect(!wire.contains("PRIVATE_LOCAL_RECEIPT") && !wire.contains("PRIVATE_LOCAL_QUERY"))
        #expect(!wire.contains("OLD_ORDINARY") && !wire.contains("NEW_ORDINARY") && !wire.contains("LARGE_ORDINARY"))
        #expect(provider.lastContextReport?.omittedPairs == 2)
        #expect(http.requests.count == 5 && dialogue.exchanges.count == 4)
    }
}
