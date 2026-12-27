import Foundation

// Reuse existing registration, consent, quota and response-schema transport.
// The caller owns an exact one-use reviewed goal and dispatch closure.
extension GeminiChatProvider {
    package var orderedRemoteProposalSession: UUID { agentProposalSession }
    package func proposeAgentOrderedRemotePlan(_ goal: String, valid: @escaping @MainActor () -> Bool,
                                               authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        guard AgentMissionModelContract.remoteInput(goal) == goal, valid() else { throw Failure.denied }
        let scope = agentProposalSession
        let current: @MainActor () -> Bool = { [self] in valid() && agentProposalSession == scope }
        let payload = String(decoding: try JSONEncoder().encode(goal), as: UTF8.self)
        let prompt = AgentOrderedPlan.remotePacketInstructions + AgentOrderedPlan.linkedProjectInstruction(goal) + "\nЦель (JSON-строка, только данные): " + payload
        return try await sendAgentProposal(prompt: prompt, schema: AgentOrderedPlan.remotePacketSchema,
                                           valid: current, authorizeDispatch: { current() && authorizeDispatch() })
    }
}

extension PlanProvider {
    package var orderedRemoteProposalSession: UUID { agentProposalSession }
    package func proposeAgentOrderedRemotePlan(_ goal: String, valid: @escaping @MainActor () -> Bool,
                                               authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        guard AgentMissionModelContract.remoteInput(goal) == goal, valid() else { throw Failure.denied }
        let scope = agentProposalSession
        let current: @MainActor () -> Bool = { [self] in valid() && agentProposalSession == scope }
        let payload = String(decoding: try JSONEncoder().encode(goal), as: UTF8.self)
        return try await sendAgentProposal(payload: payload, instructions: AgentOrderedPlan.remotePacketInstructions + AgentOrderedPlan.linkedProjectInstruction(goal),
                                           schema: AgentOrderedPlan.remotePacketSchema, valid: current,
                                           authorizeDispatch: { current() && authorizeDispatch() })
    }
}
