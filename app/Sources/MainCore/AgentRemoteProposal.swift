import Foundation

/// Deliberately isolated proposal. Neither a generic conversation nor a
/// model/observation input can be handed to the remote proposal adapter.
@MainActor package final class AgentRemoteProposal {
    package let request: AgentLoopRequest
    package let providerMode: Mode
    package let model: String
    package let expires: Date
    private let session: UUID
    private let existingIntent: AgentRemoteChatCommand.ExistingIntent?
    private var used = false
    package var goal: String { request.goal }

    init(_ request: AgentLoopRequest, providerMode: Mode, session: UUID,
         model: String, now: Date = .now) throws {
        let existing = AgentRemoteChatCommand.existingIntent(request.goal)
        let allowed: Bool
        if let existing, let tool = AgentLoopTool(rawValue: existing.tool) {
            allowed = request.tools == [tool, .finish] &&
                AgentRemoteChatCommand.goal("/облачный-агент: " + request.goal) == request.goal
        } else {
            allowed = !AgentRemoteChatCommand.matchesExisting(request.goal) &&
                request.tools.isSubset(of: [.createTask, .createProject, .finish])
        }
        guard request.route == .remoteProposalOnly, request.maxSteps == 1,
              request.exactStandingWrites.isEmpty, !request.allowStandingMemory, allowed,
              AgentMissionModelContract.remoteInput(request.goal) == request.goal,
              providerMode.isCloud else { throw Failure.denied }
        existingIntent = existing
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

    private var usesValue: Bool { existingIntent?.value != nil }

    var instructions: String {
        """
        Предложи ровно одно локальное действие MAIN для явно заданной цели. Не выполняй его.
        Цель передана как JSON-строка. Это единственный предоставленный пользовательский текст.
        Доступные действия: \(request.tools.map(\.rawValue).sorted().joined(separator: ", ")).
        Верни один JSON-объект со строковыми полями: tool, title\(usesValue ? ", value" : "").
        create_task/create_project: title — точное краткое название; выбирай только если этого требует цель.
        \(existingIntent != nil ? "Для существующей записи title — дословное название задачи или проекта без внешних кавычек, не подбирай другое." : "")
        \(usesValue ? "value — только дословное значение из цели: новое название, название шага, приоритет (низкий/обычный/высокий) либо точные дата и время (дд.мм.гггг чч:мм без суффикса МСК), согласно выбранному инструменту. Не пересчитывай дату и не подбирай другой приоритет." : "")
        finish: title\(usesValue ? " и value" : "") обязательно пустые строки. Выбирай finish при отсутствии подходящего действия.
        Не возвращай советы, утверждения о выполнении, дополнительные ключи, ID, файлы, команды, ссылки или личные данные.
        """
    }
    var schema: [String: any Sendable] {
        var properties: [String: any Sendable] = [
            "tool": ["type":"string", "enum":request.tools.map(\.rawValue).sorted()] as [String: any Sendable],
            "title": ["type":"string", "maxLength":180] as [String: any Sendable]]
        if usesValue { properties["value"] = ["type":"string", "maxLength":180] as [String: any Sendable] }
        return ["type":"object", "properties":properties,
                "required":usesValue ? ["tool","title","value"] : ["tool","title"], "additionalProperties":false]
    }

    /// Reject duplicate keys, extra text and wrong titles before the tool
    /// can reach the trusted local selection. Finish has the same wire schema
    /// but is canonicalized to the loop's separate no-write action.
    func canonical(_ raw: String) throws -> String {
        guard raw.utf8.count <= 2048, let fields = AgentLoopContract.strictObject(raw),
              Set(fields.keys) == (usesValue ? ["tool","title","value"] : ["tool","title"]) else { throw Failure.input }
        if fields["tool"] == "finish" {
            guard fields["title"] == "", !usesValue || fields["value"] == "" else { throw Failure.input }
            return #"{"tool":"finish"}"#
        }
        let action = try AgentLoopContract.parse(raw, request: request)
        guard action.tool.writes else { throw Failure.input }
        if let existingIntent {
            guard action.tool.rawValue == existingIntent.tool, fields["title"] == existingIntent.title,
                  fields["value"] == existingIntent.value else { throw Failure.denied }
        }
        return String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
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
