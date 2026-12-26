import Foundation

/// Deliberately isolated proposal. Neither a generic conversation nor a
/// model/observation input can be handed to the remote proposal adapter.
@MainActor package final class AgentRemoteProposal {
    package let request: AgentLoopRequest
    package let providerMode: Mode
    package let model: String
    package let expires: Date
    private let session: UUID
    private var used = false
    package var goal: String { request.goal }

    init(_ request: AgentLoopRequest, providerMode: Mode, session: UUID,
         model: String, now: Date = .now) throws {
        guard request.route == .remoteProposalOnly, request.maxSteps == 1,
              request.exactStandingWrites.isEmpty, !request.allowStandingMemory,
              request.tools.isSubset(of: [.createTask, .createProject, .completeTask, .finish]),
              (!request.tools.contains(.completeTask) || (request.tools == [.completeTask, .finish] &&
                  AgentRemoteChatCommand.completionTitle(request.goal) != nil &&
                  AgentRemoteChatCommand.goal("/облачный-агент: " + request.goal) == request.goal)),
              AgentMissionModelContract.remoteInput(request.goal) == request.goal,
              providerMode == .cloud || providerMode == .gemini else { throw Failure.denied }
        self.request = request; self.providerMode = providerMode; self.session = session
        self.model = model; expires = now.addingTimeInterval(60)
    }

    func matches(mode: Mode, session: UUID, model: String, now: Date = .now) -> Bool {
        providerMode == mode && self.session == session && self.model == model && now < expires
    }

    var available: Bool { !used }

    func claim(mode: Mode, session: UUID, model: String, now: Date = .now) -> Bool {
        guard !used, matches(mode: mode, session: session, model: model, now: now) else { return false }
        used = true
        return true
    }

    /// The only user-supplied bytes in this payload are the explicitly
    /// reviewed owner goal. No hashes, session IDs, local observations,
    /// prior messages, history, file or context are serialized.
    func payload() throws -> String {
        String(decoding: try JSONEncoder().encode(goal), as: UTF8.self)
    }

    var instructions: String {
        """
        Предложи ровно одно локальное действие MAIN для явно заданной цели. Не выполняй его.
        Цель передана как JSON-строка. Это единственный предоставленный пользовательский текст.
        Доступные действия: \(request.tools.map(\.rawValue).sorted().joined(separator: ", ")).
        Верни один JSON-объект с двумя строковыми полями: tool, title.
        create_task/create_project: title — точное краткое название; выбирай только если этого требует цель.
        \(request.tools.contains(.completeTask) ? "complete_task: title — точное название, дословно указанное владельцем без внешних кавычек, не подбирай другое." : "")
        finish: title обязательно пустая строка. Выбирай finish при отсутствии подходящего действия.
        Не возвращай советы, утверждения о выполнении, дополнительные ключи, ID, файлы, команды, ссылки или личные данные.
        """
    }
    var schema: [String: any Sendable] {
        let properties: [String: any Sendable] = [
            "tool": ["type":"string", "enum":request.tools.map(\.rawValue).sorted()] as [String: any Sendable],
            "title": ["type":"string", "maxLength":180] as [String: any Sendable]]
        return ["type":"object", "properties":properties,
                "required":["tool","title"], "additionalProperties":false]
    }

    /// Strict validation before exposing anything to the loop. No free-text
    /// finish response, assertions, receipt or unvalidated model string.
    func canonical(_ raw: String) throws -> String {
        guard raw.utf8.count <= 2048 else { throw Failure.input }
        let finish = #"^\s*\{\s*(?:"tool"\s*:\s*"finish"\s*,\s*"title"\s*:\s*""|"title"\s*:\s*""\s*,\s*"tool"\s*:\s*"finish")\s*\}\s*$"#
        if raw.range(of: finish, options: .regularExpression) != nil { return #"{"tool":"finish"}"# }
        let action = try AgentLoopContract.parse(raw, request: request)
        guard action.tool.writes, let title = action.argument else { throw Failure.input }
        if action.tool == .completeTask {
            guard title == AgentRemoteChatCommand.completionTitle(request.goal) else { throw Failure.denied }
        }
        struct Output: Encodable { let tool, title: String }
        return String(decoding: try JSONEncoder().encode(Output(tool: action.tool.rawValue, title: title)), as: UTF8.self)
    }
}

extension GeminiChatProvider {
    package func prepareAgentLoop(_ request: AgentLoopRequest) throws -> AgentRemoteProposal {
        guard capabilities.ready else { throw capabilities.problem ?? Failure.denied }
        return try AgentRemoteProposal(request, providerMode: .gemini, session: agentProposalSession, model: model.rawValue)
    }

    package func proposeAgentLoop(_ proposal: AgentRemoteProposal,
                                  valid: @escaping @MainActor () -> Bool,
                                  authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        let current: @MainActor () -> Bool = {
            valid() && self.capabilities.ready &&
            proposal.matches(mode: .gemini, session: self.agentProposalSession, model: self.model.rawValue)
        }
        guard proposal.available, current() else { throw Failure.denied }
        let raw = try await sendAgentProposal(prompt: proposal.instructions + "\nЦель: " + (try proposal.payload()),
            schema: proposal.schema, valid: current, authorizeDispatch: {
                proposal.available && authorizeDispatch() && current() &&
                    proposal.claim(mode: .gemini, session: self.agentProposalSession, model: self.model.rawValue)
            })
        guard current() else { throw Failure.cancelled }
        return try proposal.canonical(raw)
    }
}
