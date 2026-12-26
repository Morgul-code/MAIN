import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@Suite @MainActor struct CloudflarePreviewTests {
    private func credential() throws -> CloudflarePreview.Credential {
        try .init(account: String(repeating: "a", count: 32), token: String(repeating: "T", count: 40))
    }
    private func response(model: String = "@cf/openai/gpt-oss-20b", finish: String = "stop", content: String = "OK") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "model": model, "choices": [["message": ["role": "assistant", "content": content], "finish_reason": finish]],
            "usage": ["total_tokens": 24]
        ])
    }
    @Test func fixedEndpointAndBody() throws {
        let c = try credential()
        let r = try CloudflarePreview.request(credential: c, model: .small, question: "Test", turns: [], confirmedSyntheticFree: true)
        #expect(r.url?.absoluteString == "https://api.cloudflare.com/client/v4/accounts/\(c.account)/ai/v1/chat/completions")
        #expect(r.httpMethod == "POST")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer " + c.token)
        #expect(r.value(forHTTPHeaderField: "cf-aig-gateway-id") == nil)
        let data = try #require(r.httpBody)
        let j = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(j.keys) == ["model", "messages", "max_tokens", "stream", "options"])
        #expect(j["model"] as? String == "@cf/openai/gpt-oss-20b")
        #expect(j["max_tokens"] as? Int == 1024)
        #expect(j["stream"] as? Bool == false)
        #expect((j["options"] as? [String: Bool])?["rejectIfBusy"] == true)
        #expect((j["messages"] as? [[String: String]]) == [["role": "user", "content": "Test"]])
    }
    @Test func rejectsInvalidEndpointCredentialsAndText() throws {
        let c = try credential()
        #expect(throws: CloudflarePreview.Issue.invalidCredential) { try CloudflarePreview.Credential(account: "../evil", token: c.token) }
        #expect(throws: CloudflarePreview.Issue.invalidCredential) { try CloudflarePreview.Credential(account: c.account, token: c.token + "\nmalicious") }
        #expect(throws: CloudflarePreview.Issue.consent) { try CloudflarePreview.request(credential: c, model: .large, question: "Test", turns: [], confirmedSyntheticFree: false) }
        for question in ["", String(repeating: "п", count: 2048), c.token, c.account, "foo\0bar"] {
            #expect(throws: CloudflarePreview.Issue.invalidInput) { try CloudflarePreview.request(credential: c, model: .large, question: question, turns: [], confirmedSyntheticFree: true) }
        }
        let history: [CloudflarePreview.Turn] = [.init(question: "Test", answer: String(repeating: "a", count: 8192))]
        #expect(throws: CloudflarePreview.Issue.invalidInput) { try CloudflarePreview.request(credential: c, model: .large, question: "more", turns: history, confirmedSyntheticFree: true) }
    }
    @Test func responseValidation() throws {
        let good = try response()
        #expect(try CloudflarePreview.decode(status: 200, body: good, model: .small) == .init(text: "OK", totalTokens: 24))
        #expect(throws: CloudflarePreview.Issue.limit) { try CloudflarePreview.decode(status: 429, body: good, model: .small) }
        #expect(throws: CloudflarePreview.Issue.denied) { try CloudflarePreview.decode(status: 403, body: good, model: .small) }
        #expect(throws: CloudflarePreview.Issue.malformed) { try CloudflarePreview.decode(status: 200, body: good, model: .large) }
        #expect(throws: CloudflarePreview.Issue.malformed) { try CloudflarePreview.decode(status: 200, body: Data(repeating: 0, count: 262_145), model: .small) }
        let incomplete = try response(finish: "length")
        #expect(throws: CloudflarePreview.Issue.incomplete) { try CloudflarePreview.decode(status: 200, body: incomplete, model: .small) }
        let wrapped = try JSONSerialization.data(withJSONObject: ["success": true, "result": JSONSerialization.jsonObject(with: good)])
        #expect(try CloudflarePreview.decode(status: 200, body: wrapped, model: .small).text == "OK")
    }
    @Test func sessionRequiresOptInAndNoFallback() async throws {
        let c = try credential(); let good = try response()
        var requests: [URLRequest] = []
        let flow = CloudflareDialogue(fetch: { r in requests.append(r); return (requests.count == 2 ? 429 : 200, good) })
        await #expect(throws: CloudflarePreview.Issue.consent) { try await flow.send("First", credential: c, model: .small) }
        #expect(requests.isEmpty)
        flow.authorize(c, model: .small, confirmedSyntheticFree: true)
        #expect(try await flow.send("First", credential: c, model: .small).text == "OK")
        #expect(flow.turns.count == 1)
        await #expect(throws: CloudflarePreview.Issue.limit) { try await flow.send("Second", credential: c, model: .small) }
        #expect(requests.count == 2 && flow.attempts == 2 && flow.turns.count == 1)
        let body = try #require(requests.last?.httpBody)
        let j = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((j["messages"] as? [[String: String]]) == [["role": "user", "content": "First"], ["role": "assistant", "content": "OK"], ["role": "user", "content": "Second"]])
        await #expect(throws: CloudflarePreview.Issue.consent) { try await flow.send("Switch", credential: c, model: .large) }
        flow.reset()
        await #expect(throws: CloudflarePreview.Issue.consent) { try await flow.send("Reset", credential: c, model: .small) }
        #expect(requests.count == 2 && flow.turns.isEmpty)
    }
    @Test func boundedAttemptsAndCancellation() async throws {
        let c = try credential(); let good = try response()
        var count = 0
        let flow = CloudflareDialogue(fetch: { _ in count += 1; return (503, good) })
        flow.authorize(c, model: .small, confirmedSyntheticFree: true)
        for _ in 0..<6 { await #expect(throws: CloudflarePreview.Issue.unavailable) { try await flow.send("Try", credential: c, model: .small) } }
        await #expect(throws: CloudflarePreview.Issue.limit) { try await flow.send("Too many", credential: c, model: .small) }
        #expect(count == 6 && flow.turns.isEmpty)
        let interrupted = CloudflareDialogue(fetch: { _ in throw CancellationError() })
        interrupted.authorize(c, model: .small, confirmedSyntheticFree: true)
        await #expect(throws: CloudflarePreview.Issue.cancelled) { try await interrupted.send("Cancel", credential: c, model: .small) }
        #expect(interrupted.turns.isEmpty && interrupted.attempts == 1)
    }
}
