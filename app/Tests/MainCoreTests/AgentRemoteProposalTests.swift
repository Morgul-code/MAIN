import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class RemoteProposalHTTP: Transport {
    var sent: [URLRequest] = []
    var output = #"{"tool":"create_task","title":"Описать макет"}"#
    var status = 200
    var callback: (() -> Void)?
    func fetch(_ request: URLRequest) async throws -> Reply {
        sent.append(request)
        callback?()
        return .init(status: status, body: try JSONSerialization.data(withJSONObject: [
            "modelVersion": GeminiProbe.Model.lite.rawValue, "candidates": [[
                "finishReason":"STOP", "content":["role":"model", "parts":[["text":output]]]
            ]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw URLError(.unsupportedURL)
    }
}

@MainActor struct AgentRemoteProposalTests {
    private func request(tools: Set<AgentLoopTool> = [.createTask, .finish]) throws -> AgentLoopRequest {
        try .init(scope: UUID(), goal: "Создать задачу для вымышленного макета", route: .remoteProposalOnly,
                  tools: tools, remoteGoalReviewed: true)
    }
    private func provider(_ http: RemoteProposalHTTP) throws -> GeminiChatProvider {
        let p = GeminiChatProvider(probe: GeminiProbe(http: http))
        try p.configure(key: "fixture-" + UUID().uuidString)
        p.allowFree(true)
        return p
    }

    @Test func exactPayloadAndOneUsageThroughGeminiAdapter() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http)
        let r = try request(tools: [.createTask, .readMemory, .readTasks, .finish])
        let preview = try p.prepareAgentLoop(r)
        #expect(preview.goal == r.goal && http.sent.isEmpty)
        let raw = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        #expect(try AgentLoopContract.parse(raw, request: r) == .createTask(title: "Описать макет"))
        #expect(http.sent.count == 1)
        let data = try #require(http.sent[0].httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let content = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(content.first?["parts"] as? [[String: String]])
        #expect(content.count == 1 && parts.count == 1)
        let prompt = try #require(parts[0]["text"])
        let expected = preview.instructions + "\nЦель: " + (try preview.payload())
        #expect(prompt == expected)
        #expect(!prompt.contains("read_memory") && !prompt.contains("observations") && !prompt.contains(r.scope.uuidString))
        let config = try #require(body["generationConfig"] as? [String: Any])
        let schema = try #require(config["responseJsonSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let field = try #require(properties["tool"] as? [String: Any])
        #expect(field["enum"] as? [String] == ["create_task","finish"])
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 1)
    }

    @Test func deniedOrChangedConsentAndForeignSessionDoNotDispatch() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http), other = try provider(http)
        let r = try request()
        let preview = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { false })
        }
        await #expect(throws: Failure.denied) {
            _ = try await other.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        p.allowFree(false)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.isEmpty)
        #expect(throws: Failure.geminiBudget) { _ = try p.prepareAgentLoop(r) }
        p.allowFree(true)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
        }
        let changedModel = try p.prepareAgentLoop(r)
        p.choose(.flash); p.choose(.lite)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(changedModel, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.isEmpty)
        let local = try AgentLoopRequest(scope: UUID(), goal: "Synthetic goal")
        #expect(throws: Failure.denied) { _ = try p.prepareAgentLoop(local) }
    }

    @Test func malformedClaimReadAndUnapprovedWriteNeverReturnAction() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http), r = try request()
        for bad in [#"{"tool":"finish","answer":"Создал задачу"}"#,
                    #"{"tool":"finish","title":"Задача создана"}"#,
                    #"{"tool":"read_memory","query":"секрет"}"#,
                    #"{"tool":"create_project","title":"Не разрешён"}"#,
                    #"{"tool":"create_task","tool":"create_task","title":"Дубликат ключа"}"#,
                    #"{"tool":"create_task","title":"Макет","receipt":"сохранено"}"#] {
            http.output = bad
            let preview = try p.prepareAgentLoop(r)
            await #expect(throws: (any Error).self) {
                _ = try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true })
            }
        }
        #expect(http.sent.count == 6)
        http.output = #"{"title":"","tool":"finish"}"#
        let preview = try p.prepareAgentLoop(r)
        #expect(try await p.proposeAgentLoop(preview, valid: { true }, authorizeDispatch: { true }) == #"{"tool":"finish"}"#)
    }

    @Test func noRetryAfterQuotaOrConsentRevocationDuringRequest() async throws {
        let http = RemoteProposalHTTP(), p = try provider(http), r = try request()
        http.status = 429
        let first = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.geminiQuota) {
            _ = try await p.proposeAgentLoop(first, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 1)
        await #expect(throws: Failure.denied) {
            _ = try await p.proposeAgentLoop(first, valid: { true }, authorizeDispatch: { true })
        }
        http.status = 200; http.callback = { p.allowFree(false) }
        let second = try p.prepareAgentLoop(r)
        await #expect(throws: Failure.cancelled) {
            _ = try await p.proposeAgentLoop(second, valid: { true }, authorizeDispatch: { true })
        }
        #expect(http.sent.count == 2)
    }
}
