import Foundation
import Observation

@Observable @MainActor package final class LocalProvider: AIProvider {
    static let origin = "http://127.0.0.1:11438"
    static let digest = "8f68893c685c3ddff2aa3fffce2aa60a30bb2da65ca488b61fff134a4d1730e7"
    static let tag = "qwen3:1.7b"
    private let http: any Transport
    private let endpoint: String
    private var issue: Failure? = .localMissing

    package convenience init() { self.init(endpoint: Self.origin, http: HTTP(local: true)) }
    init(endpoint: String, http: any Transport) {
        self.endpoint = endpoint
        self.http = http
    }

    package var capabilities: Capabilities {
        .init(mode: .local, model: "Qwen3 1.7B", problem: issue)
    }

    private struct Tags: Decodable {
        struct Model: Decodable { let name, digest: String }
        let models: [Model]
    }

    private struct Chunk: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message?
        let done: Bool?
        let done_reason, error: String?
    }

    // Only the pinned local model can receive text. Never pull, follow redirects or route to cloud.
    package func check() async throws {
        do {
            guard endpoint == Self.origin else { throw Failure.unsafeEndpoint }
            var req = URLRequest(url: URL(string: endpoint + "/api/tags")!)
            req.timeoutInterval = 3
            let data = try await http.fetch(req).checked()
            let tags = try JSONDecoder().decode(Tags.self, from: data)
            guard tags.models.contains(where: {
                $0.name == Self.tag && $0.digest == Self.digest
            }) else { throw Failure.localMissing }
            issue = nil
        } catch {
            if Task.isCancelled { throw CancellationError() }
            issue = (error as? Failure) == .unsafeEndpoint ? .unsafeEndpoint : .localMissing
            throw issue ?? .localMissing
        }
    }

    func candidate(_ source: String) async throws -> String {
        try await structuredCandidate(source, instructions: CandidateReader.instructions, schema: CandidateReader.schema(for: source))
    }

    package func proposeAction(_ request: ActionRequest) async throws -> String {
        guard request.kind != .clarify, ActionRequest.classify(request.source) == request else { throw Failure.denied }
        return try await structuredCandidate(request.source, instructions: request.instructions, schema: request.schema)
    }

    private func structuredCandidate(_ source: String, instructions: String, schema: [String: any Sendable]) async throws -> String {
        try await check()
        var req = URLRequest(url: URL(string: endpoint + "/api/chat")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.tag, "stream": false, "think": false, "format": schema,
            "messages": [["role": "system", "content": instructions], ["role": "user", "content": source]],
            "options": ["temperature": 0, "num_ctx": 4096, "num_predict": 320]
        ], options: .sortedKeys)
        let response = try await http.fetch(req)
        let chunk = try JSONDecoder().decode(Chunk.self, from: response.checked())
        guard chunk.done == true, chunk.done_reason == "stop", chunk.error == nil,
              let text = chunk.message?.content else { throw Failure.interrupted }
        return text
    }

    package func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        try await check()
        let input = [Turn(role: .system, content: Persona.localInstructions(messages))] + messages
        var req = URLRequest(url: URL(string: endpoint + "/api/chat")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Self.tag, "stream": true, "think": false,
            "messages": input.map { ["role": $0.role.rawValue, "content": $0.content] },
            "options": ["temperature": 0.2, "num_ctx": 4096, "num_predict": 512,
                        "repeat_last_n": 128, "repeat_penalty": 1.12]
        ])
        do {
            try await http.lines(req) { line in
                let chunk = try JSONDecoder().decode(Chunk.self, from: Data(line.utf8))
                guard chunk.error == nil, let done = chunk.done else { throw Failure.provider }
                if let text = chunk.message?.content, !text.isEmpty { emit(text) }
                if done && chunk.done_reason != "stop" { throw Failure.interrupted }
                return done
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if error is URLError { issue = .localMissing; throw Failure.localMissing }
            throw Failure.safe(error)
        }
    }
}
