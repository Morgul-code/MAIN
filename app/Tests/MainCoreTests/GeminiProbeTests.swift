import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class GeminiMock: Transport {
    var responses: [Reply] = []
    var requests: [URLRequest] = []
    var delay = false
    var failure: URLError?
    var streamCalls = 0
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        if delay { try await Task.sleep(for: .seconds(30)) }
        if let failure { throw failure }
        guard !responses.isEmpty else { throw URLError(.notConnectedToInternet) }
        return responses.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        streamCalls += 1; throw URLError(.unsupportedURL)
    }
    func enqueue(_ value: Any, status: Int = 200) throws {
        responses.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: value)))
    }
}

@MainActor struct GeminiProbeTests {
    private var syntheticKey: String { "fixture-" + UUID().uuidString }
    private func response(_ model: GeminiProbe.Model, text: String = "OK", finish: String = "STOP") -> [String: Any] {
        ["modelVersion": model.rawValue, "candidates": [["finishReason": finish,
          "content": ["role": "model", "parts": [["thought": true, "text": "not output"], ["text": text, "thoughtSignature": "ignored"]]]]],
         "usageMetadata": ["totalTokenCount": 5]]
    }
    @Test func explicitConsentAndKeyValidationBlockEveryCall() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        await #expect(throws: GeminiProbe.Issue.consent) { try await probe.send(model: .lite, example: .connection, key: key, confirmedFree: false) }
        for invalid in ["", "small", key + "\n", key + " ", key + "\"", String(repeating: "A", count: 513)] {
            await #expect(throws: GeminiProbe.Issue.invalidKey) { try await probe.send(model: .lite, example: .connection, key: invalid, confirmedFree: true) }
        }
        #expect(http.requests.isEmpty && http.streamCalls == 0)
    }
    @Test func fixedExamplesOnlyAndModelSpecificHTTPSRequests() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        for model in GeminiProbe.Model.allCases {
            for example in GeminiProbe.Example.allCases {
                try http.enqueue(response(model))
                let result = try await probe.send(model: model, example: example, key: key, confirmedFree: true)
                #expect(result.model == model && result.text == "OK" && result.tokens == 5)
                let req = try #require(http.requests.last)
                #expect(req.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):generateContent")
                #expect(req.httpMethod == "POST")
                #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == key)
                #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
                #expect(req.timeoutInterval == 45)
                let body = try #require(req.httpBody)
                #expect(!String(decoding: body, as: UTF8.self).contains(key))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(Set(json.keys) == ["contents", "generationConfig"])
                let contents = try #require(json["contents"] as? [[String: Any]])
                #expect(contents.count == 1 && contents.first?["role"] as? String == "user")
                let parts = try #require(contents.first?["parts"] as? [[String: String]])
                #expect(parts == [["text":example.prompt]])
                let config = try #require(json["generationConfig"] as? [String: Int])
                #expect(config == ["temperature":0,"maxOutputTokens":512])
            }
        }
        #expect(http.requests.count == GeminiProbe.Model.allCases.count * GeminiProbe.Example.allCases.count)
        #expect(http.streamCalls == 0)
    }
    @Test func statusesAndErrorsNeverRetryOrExposeRawProviderBody() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        let cases: [(Int, GeminiProbe.Issue)] = [(400,.rejected),(401,.rejected),(403,.rejected),(404,.unsupported),
            (429,.quota),(503,.unavailable),(302,.invalidResponse),(500,.invalidResponse)]
        for (code,issue) in cases {
            let before = http.requests.count
            try http.enqueue(["error":["message":key]], status: code)
            await #expect(throws: issue) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
            #expect(http.requests.count == before+1)
            #expect(!issue.message.contains(key))
        }
        http.failure = URLError(.serverCertificateUntrusted)
        await #expect(throws: GeminiProbe.Issue.offline) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        #expect(http.requests.count == cases.count+1 && http.streamCalls == 0)
    }
    @Test func noPartialOutputWrongModelOrKeyEcho() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        let bad: [([String: Any], GeminiProbe.Issue)] = [
            (response(.flash), .invalidResponse),
            (response(.lite, text: "partial", finish: "MAX_TOKENS"), .incomplete),
            (response(.lite, text: key), .invalidResponse),
            (response(.lite, text: "\n  "), .invalidResponse),
            (["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["thought":true,"text":"private"]]]]]],.invalidResponse),
            (["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["functionCall":["name":"nothing"]]]]]]],.invalidResponse)
        ]
        for (value,issue) in bad {
            try http.enqueue(value)
            await #expect(throws: issue) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        }
        http.responses.append(.init(status:200,body:Data(repeating:65,count:256_001)))
        await #expect(throws: GeminiProbe.Issue.invalidResponse) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        #expect(http.requests.count == bad.count+1)
    }
    @Test func cancellationAndConcurrentCallDoNotProduceAnotherRequest() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        http.delay = true
        let running = Task { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        for _ in 0..<1000 where http.requests.isEmpty { await Task.yield() }
        #expect(http.requests.count == 1)
        await #expect(throws: GeminiProbe.Issue.busy) { try await probe.send(model:.flash,example:.plan,key:key,confirmedFree:true) }
        running.cancel()
        await #expect(throws: GeminiProbe.Issue.cancelled) { try await running.value }
        #expect(http.requests.count == 1)
        http.delay = false
        try http.enqueue(response(.lite))
        let result=try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true)
        #expect(result.text == "OK" && http.requests.count == 2)
    }
}
