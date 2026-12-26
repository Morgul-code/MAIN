import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class LocalModelHTTP: Transport {
    var replies: [Reply] = []
    var sent: [URLRequest] = []
    var linesResponse = [#"{"message":{"content":"OK"},"done":false}"#, #"{"done":true,"done_reason":"stop"}"#]
    func enqueue(_ object: Any) throws {
        replies.append(.init(status: 200, body: try JSONSerialization.data(withJSONObject: object)))
    }
    func catalog(_ rows: [(String, String)]) throws {
        try enqueue(["models": rows.map { ["name": $0.0, "digest": $0.1] }])
    }
    func fetch(_ request: URLRequest) async throws -> Reply {
        sent.append(request)
        guard !replies.isEmpty else { throw Failure.localMissing }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        sent.append(request)
        for line in linesResponse { if try read(line) { return } }
        throw Failure.interrupted
    }
}

@MainActor struct LocalModelSelectionTests {
    @Test(arguments: LocalProvider.Model.allCases)
    func exactPinnedModelReceivesOnlyLoopbackRequest(_ model: LocalProvider.Model) async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        local.choose(model)
        try http.catalog([(model.rawValue, model.digest)])
        var answer = ""
        try await local.stream([.init(role: .user, content: "Проверочный текст")]) { answer += $0 }
        #expect(answer == "OK" && local.installed == [model] && local.capabilities.ready)
        #expect(http.sent.count == 2 && http.sent.allSatisfy { $0.url?.host == "127.0.0.1" })
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == model.rawValue && json["think"] as? Bool == false)
    }

    @Test func missingOrChangedModelNeverFallsBack() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        local.choose(.balanced)
        try http.catalog([(LocalProvider.Model.compact.rawValue, LocalProvider.Model.compact.digest),
                          (LocalProvider.Model.balanced.rawValue, "changed")])
        await #expect(throws: Failure.localMissing) { try await local.stream([.init(role: .user, content: "Проверка")]) { _ in } }
        #expect(local.installed == [.compact] && local.model == .balanced)
        #expect(http.sent.count == 1 && http.sent[0].httpBody == nil)
    }

    @Test func structuredActionsUseExactSelectedModel() async throws {
        let http = LocalModelHTTP(), local = LocalProvider(endpoint: LocalProvider.origin, http: http)
        let model = LocalProvider.Model.large
        local.choose(model)
        try http.catalog([(model.rawValue, model.digest)])
        try http.enqueue(["done": true, "done_reason": "stop", "message": ["content": "synthetic"]])
        let action = try #require(ActionRequest.classify("Добавь задачу проверить чертёж завтра"))
        #expect(try await local.proposeAction(action) == "synthetic")
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == model.rawValue && json["format"] != nil && json["stream"] as? Bool == false)
    }
}
