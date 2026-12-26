import Foundation

extension OpenRouterProvider {
    package func prepareAgentLoop(_ request: AgentLoopRequest) throws -> AgentRemoteProposal {
        guard capabilities.ready, !busy, let session = sessionID,
              models.first(where: { $0.id == selectedModelID })?.supportsTools == true
        else { throw capabilities.problem ?? Failure.unsupported }
        return try AgentRemoteProposal(request, providerMode: .openrouter, session: session, model: selectedModelID)
    }

    /// The reviewed owner goal is the only user text. The tool arguments are
    /// merely a proposed action; the local AgentLoop performs review, exact
    /// selection, revision validation and mutation. No result goes to OpenRouter.
    package func proposeAgentLoop(_ proposal: AgentRemoteProposal,
                                  valid: @escaping @MainActor () -> Bool,
                                  authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        guard let session = sessionID, proposal.available else { throw Failure.denied }
        let current: @MainActor () -> Bool = {
            valid() && self.capabilities.ready && self.sessionID == session &&
                proposal.matches(mode: .openrouter, session: session, model: self.selectedModelID)
        }
        guard current() else { throw Failure.denied }
        let tool = OpenRouterToolDefinition(name: "main_action", description: proposal.instructions,
                                            parameters: proposal.schema)
        let raw = try await proposeTool(goal: proposal.payload(), tool: tool,
            valid: current, authorizeDispatch: {
                proposal.available && authorizeDispatch() && current() &&
                    proposal.claim(mode: .openrouter, session: session, model: self.selectedModelID)
            })
        guard current() else { throw Failure.cancelled }
        return try proposal.canonical(raw)
    }
}
