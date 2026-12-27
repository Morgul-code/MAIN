import Foundation
import Observation

@Observable @MainActor package final class LocalProvider: AIProvider {
    static let origin = "http://127.0.0.1:11438"
    static let digest = "8f68893c685c3ddff2aa3fffce2aa60a30bb2da65ca488b61fff134a4d1730e7"
    static let tag = "qwen3:1.7b"
    package enum Model: String, CaseIterable, Identifiable, Sendable {
        case compact = "qwen3:1.7b"
        case balanced = "qwen3.5:4b"
        case large = "qwen3.5:9b"
        package var id: String { rawValue }
        package var title: String {
            switch self {
            case .compact: "Qwen3 1.7B · быстрый"
            case .balanced: "Qwen3.5 4B · сбалансированный"
            case .large: "Qwen3.5 9B · более тяжёлый"
            }
        }
        package var digest: String {
            switch self {
            case .compact: "8f68893c685c3ddff2aa3fffce2aa60a30bb2da65ca488b61fff134a4d1730e7"
            case .balanced: "d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04"
            case .large: "56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90"
            }
        }
        package var download: String {
            switch self {
            case .compact: "≈ 1.4 ГБ"
            case .balanced: "≈ 3.3 ГБ"
            case .large: "≈ 6.6 ГБ"
            }
        }
    }
    package let telemetry = ModelUsageTelemetry(provider: .ollama)
    package private(set) var model: Model = .compact
    package private(set) var installed: Set<Model> = []
    package private(set) var catalogReachable = false
    package private(set) var connectionDetail = "Подключение ещё не проверено."

    package func choose(_ next: Model) {
        guard model != next else { return }
        model = next
        issue = .localMissing
        connectionDetail = "Выбрана другая модель; проверьте подключение."
    }

    private let http: any Transport
    private let endpoint: String
    private var issue: Failure? = .localMissing

    package convenience init() { self.init(endpoint: Self.origin, http: HTTP(local: true)) }
    init(endpoint: String, http: any Transport) {
        self.endpoint = endpoint
        self.http = http
    }

    package var capabilities: Capabilities {
        .init(mode: .local, model: model.title, problem: issue)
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

    // Only the explicitly selected, pinned local model may receive text.
    // Never pull, silently substitute, follow redirects or route to cloud.
    package func check() async throws { _ = try await verifiedModel() }

    private func verifiedModel() async throws -> Model {
        let selection = model
        var sawCatalog = false
        do {
            guard endpoint == Self.origin else { throw Failure.unsafeEndpoint }
            var req = URLRequest(url: URL(string: endpoint + "/api/tags")!)
            req.timeoutInterval = 3
            let data = try await http.fetch(req).checked()
            let tags = try JSONDecoder().decode(Tags.self, from: data)
            try Task.checkCancellation()
            guard selection == model else { throw Failure.cancelled }
            installed = Set(Model.allCases.filter { known in
                tags.models.contains(where: { $0.name == known.rawValue && $0.digest == known.digest })
            })
            sawCatalog = true
            catalogReachable = true
            guard installed.contains(selection) else {
                connectionDetail = tags.models.contains { $0.name == selection.rawValue }
                    ? "Модель найдена, но контрольная сумма не совпадает. MAIN не будет её запускать."
                    : "Сервер отвечает, но выбранная модель не установлена в каталоге MAIN."
                throw Failure.localMissing
            }
            connectionDetail = "Сервер отвечает, версия модели совпадает."
            issue = nil
            return selection
        } catch {
            if Task.isCancelled || selection != model { throw CancellationError() }
            issue = (error as? Failure) == .unsafeEndpoint ? .unsafeEndpoint : .localMissing
            if !sawCatalog {
                catalogReachable = false
                installed = []
                connectionDetail = "Локальный сервер не вернул каталог моделей на 127.0.0.1:11438."
            }
            throw issue ?? .localMissing
        }
    }

    func candidate(_ source: String) async throws -> String {
        try await structuredCandidate(source, instructions: CandidateReader.instructions, schema: CandidateReader.schema(for: source), module: .memory)
    }

    package func proposeAction(_ request: ActionRequest) async throws -> String {
        guard request.kind != .clarify, ActionRequest.classify(request.source) == request else { throw Failure.denied }
        return try await structuredCandidate(request.source, instructions: request.instructions, schema: request.schema, module: .planning)
    }

    package func proposeAgentMission(_ goal: String, context: [String] = [],
                                     valid: @escaping @MainActor () -> Bool = { true },
                                     authorizeDispatch: @escaping @MainActor () -> Bool = { true }) async throws -> String {
        guard valid(), let input = AgentMissionModelContract.input(goal: goal, context: context) else { throw Failure.denied }
        return try await structuredCandidate(input, instructions: AgentMissionModelContract.instructions,
                                             schema: AgentMissionModelContract.schema, module: .planning, maxTokens: 640, valid: valid, authorizeDispatch: authorizeDispatch)
    }

    package func proposeAgentOrderedPlan(_ goal: String, valid: @escaping @MainActor () -> Bool) async throws -> String {
        guard valid(), let input = AgentMissionModelContract.input(goal: goal, context: []) else { throw Failure.denied }
        return try await structuredCandidate(input, instructions: AgentOrderedPlan.modelInstructions + AgentOrderedPlan.linkedProjectInstruction(goal),
                                             schema: AgentOrderedPlan.modelSchema, module: .planning,
                                             maxTokens: 900, valid: valid)
    }

    package func proposeAgentMemoryQuery(_ goal: String, valid: @escaping @MainActor () -> Bool = { true }) async throws -> String {
        guard valid(), let source = AgentMemoryTool.proposalInput(goal: goal) else { throw Failure.denied }
        return try await structuredCandidate(source, instructions: AgentMemoryTool.proposalInstructions,
                                             schema: AgentMemoryTool.proposalSchema, module: .memory, maxTokens: 160, valid: valid)
    }

    package func proposeAgentLoop(_ input: AgentLoopModelInput, valid: @escaping @MainActor () -> Bool,
                                  authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        guard valid(), input.payload.utf8.count <= 14_000 else { throw Failure.denied }
        return try await structuredCandidate(input.payload, instructions: input.instructions, schema: input.schema, module: .planning,
                                             maxTokens: 760, valid: valid, authorizeDispatch: authorizeDispatch)
    }

    private func structuredCandidate(_ source: String, instructions: String, schema: [String: any Sendable],
                                     module: ModelUsageModule = .other, maxTokens: Int = 320, valid: @escaping @MainActor () -> Bool = { true },
                                     authorizeDispatch: @escaping @MainActor () -> Bool = { true }) async throws -> String {
        let selected = try await verifiedModel()
        guard valid() else { throw Failure.denied }
        var req = URLRequest(url: URL(string: endpoint + "/api/chat")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": selected.rawValue, "stream": false, "think": false, "format": schema,
            "messages": [["role": "system", "content": instructions], ["role": "user", "content": source]],
            "options": ["temperature": 0, "num_ctx": 4096, "num_predict": maxTokens]
        ], options: .sortedKeys)
        try Task.checkCancellation()
        guard valid(), authorizeDispatch() else { throw Failure.denied }
        let ticket = telemetry.begin(module)
        var sample = ModelUsageSample(), status: ModelUsageCompletion = .failed
        defer { telemetry.finish(ticket, completion: status, sample: sample) }
        do {
            let response = try await http.fetch(req)
            if response.status == 200 { sample = .ollama(response.body) }
            try Task.checkCancellation()
            guard selected == model else { throw CancellationError() }
            guard valid() else { throw Failure.denied }
            let chunk = try JSONDecoder().decode(Chunk.self, from: response.checked())
            guard chunk.done == true, chunk.done_reason == "stop", chunk.error == nil,
                  let text = chunk.message?.content else { throw Failure.interrupted }
            status = .completed
            return text
        } catch {
            if Task.isCancelled || Failure.safe(error) == .cancelled { status = .cancelled }
            throw error
        }
    }

    package func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        let selected = try await verifiedModel()
        let input = [Turn(role: .system, content: Persona.localInstructions(messages))] + messages
        var req = URLRequest(url: URL(string: endpoint + "/api/chat")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": selected.rawValue, "stream": true, "think": false,
            "messages": input.map { ["role": $0.role.rawValue, "content": $0.content] },
            "options": ["temperature": 0.2, "num_ctx": 4096, "num_predict": 512,
                        "repeat_last_n": 128, "repeat_penalty": 1.12]
        ])
        let ticket = telemetry.begin(.chat)
        var sample = ModelUsageSample(), status: ModelUsageCompletion = .failed
        defer { telemetry.finish(ticket, completion: status, sample: sample) }
        do {
            try await http.lines(req) { line in
                guard selected == self.model else { throw CancellationError() }
                let bytes = Data(line.utf8)
                let chunk = try JSONDecoder().decode(Chunk.self, from: bytes)
                if chunk.done == true { sample = .ollama(bytes) }
                guard chunk.error == nil, let done = chunk.done else { throw Failure.provider }
                if let text = chunk.message?.content, !text.isEmpty { emit(text) }
                if done && chunk.done_reason != "stop" { throw Failure.interrupted }
                return done
            }
            status = .completed
        } catch {
            if Task.isCancelled || Failure.safe(error) == .cancelled { status = .cancelled }
            if Task.isCancelled { throw CancellationError() }
            if error is URLError { issue = .localMissing; throw Failure.localMissing }
            throw Failure.safe(error)
        }
    }
}
