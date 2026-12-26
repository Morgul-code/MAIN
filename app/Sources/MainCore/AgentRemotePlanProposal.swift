import Foundation

extension PlanProvider {
    package func prepareAgentLoop(_ request: AgentLoopRequest) throws -> AgentRemoteProposal {
        guard capabilities.ready, !busy, let model = selectedModel else { throw capabilities.problem ?? Failure.busy }
        return try AgentRemoteProposal(request, providerMode: .cloud, session: agentProposalSession, model: model.slug)
    }

    package func proposeAgentLoop(_ proposal: AgentRemoteProposal,
                                  valid: @escaping @MainActor () -> Bool,
                                  authorizeDispatch: @escaping @MainActor () -> Bool) async throws -> String {
        guard let model = selectedModel, proposal.available else { throw Failure.denied }
        let current: @MainActor () -> Bool = {
            valid() && self.capabilities.ready && self.selectedModel == model &&
                proposal.matches(mode: .cloud, session: self.agentProposalSession, model: model.slug)
        }
        guard current() else { throw Failure.denied }
        let raw = try await sendAgentProposal(payload: proposal.payload(), instructions: proposal.instructions,
            schema: proposal.schema, valid: current, authorizeDispatch: {
                proposal.available && authorizeDispatch() && current() &&
                    proposal.claim(mode: .cloud, session: self.agentProposalSession, model: model.slug)
            })
        guard current() else { throw Failure.cancelled }
        return try proposal.canonical(raw)
    }
}
