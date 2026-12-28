import Foundation
import MainDomain

/// A provider descriptor describes capability, never permission to disclose
/// tool results. The native composer installs the local binding only.
@MainActor struct IntelligenceProvider {
    let adapter: any DescribedModelProvider
    let registry: ModelProviderRegistry
    private let expected: ModelProviderDescriptor?
    private let revision: UUID?
    private let review: (@MainActor (AgentLoopModelInput) -> Bool)?

    init(local: LocalProvider, registry: ModelProviderRegistry?) {
        self.adapter = local
        self.registry = registry ?? .init(adapters: [local])
        expected = local.modelDescriptor
        revision = local.configurationRevision
        review = nil
    }

    /// The caller must review each exact packet, including *subsequent*
    /// tool results. No implicit reuse of normal chat or memory permissions.
    init(reviewed adapter: any DescribedModelProvider, registry: ModelProviderRegistry,
         authorize: @escaping @MainActor (AgentLoopModelInput) -> Bool) throws {
        guard let descriptor = adapter.modelDescriptor, descriptor.ready,
              descriptor.toolInteraction == .reviewedProposal, descriptor.capabilities.contains(.structuredOutput),
              registry.resolve(descriptor.id) === adapter,
              adapter is PlanProvider || (adapter as? GeminiChatProvider)?.model == .lite else { throw Failure.denied }
        self.adapter = adapter
        self.registry = registry
        self.expected = descriptor
        self.revision = (adapter as? GeminiChatProvider)?.sessionID ?? adapter.configurationRevision
        self.review = authorize
    }

    var current: Bool {
        guard let expected, let now = adapter.modelDescriptor, now.id == expected.id,
              now.capabilities.contains(.structuredOutput), ((adapter as? GeminiChatProvider)?.sessionID ?? adapter.configurationRevision) == revision,
              registry.resolve(expected.id, requireReady: review != nil) === adapter else { return false }
        return review == nil ? now.toolInteraction == .localControlledProposal : now == expected
    }

    func propose(_ input: AgentLoopModelInput, space: Workspace, valid: @escaping @MainActor () -> Bool) async throws -> String {
        guard current, valid(), input.payload.utf8.count <= 11000 else { throw Failure.denied }
        if let local = adapter as? LocalProvider, review == nil {
            return try await local.proposeAgentLoop(input, valid: valid, authorizeDispatch: valid)
        }
        guard let review, review(input), current, valid() else { throw Failure.denied }
        let telemetry: ModelUsageTelemetry
        if let plan = adapter as? PlanProvider { telemetry = plan.telemetry }
        else if let gemini = adapter as? GeminiChatProvider { telemetry = gemini.telemetry }
        else { throw Failure.denied }
        func counters() -> ObservedUsageTotals {
            telemetry.summaries.first { $0.contour == .personal && $0.module == .planning }?.totals ?? .init()
        }
        let before = counters()
        // Bound by the serialized packet, schema, and framing. Both native
        // proposal adapters cap output at 512, independently of chat effort.
        let schema = try JSONSerialization.data(withJSONObject: input.schema)
        let size = input.payload.utf8.count + input.instructions.utf8.count + schema.count
        let estimate = ModelUsageEstimate(inputBound: Int64(size * 2 + 1024), outputBound: 512, price: .free)
        let ticket: ModelBudgetTicket
        do { ticket = try space.reserveModelCall(estimate: estimate, module: .planning, contour: .personal) }
        catch { throw Failure.budget }
        let output: String
        do {
            output = try await remote(input, valid: valid)
        } catch {
            // Unknown usage retains the full reservation even after cancellation.
            try space.finishModelCall(ticket: ticket, usage: .init(), unexpectedBilling: false)
            throw error
        }
        let after = counters()
        let known = after.completed == before.completed + 1 && after.attempted == before.attempted + 1 &&
            after.unknownInput == before.unknownInput && after.unknownTotal == before.unknownTotal &&
            !after.saturated && after.inputTokens >= before.inputTokens && after.totalTokens >= before.totalTokens
        let used = after.totalTokens - before.totalTokens
        let prompt = after.inputTokens - before.inputTokens
        let actual: ModelUsageActual = known && used >= prompt && used > 0
            ? .init(inputTokens: prompt, outputTokens: used - prompt, costMicros: 0) : .init()
        try space.finishModelCall(ticket: ticket, usage: actual, unexpectedBilling: false)
        return output
    }

    private func remote(_ input: AgentLoopModelInput, valid: @escaping @MainActor () -> Bool) async throws -> String {
        guard current, valid() else { throw Failure.denied }
        if let plan = adapter as? PlanProvider {
            return try await plan.sendAgentProposal(payload: input.payload, instructions: input.instructions,
                schema: input.schema, valid: valid, authorizeDispatch: valid)
        }
        if let gemini = adapter as? GeminiChatProvider {
            return try await gemini.sendAgentProposal(prompt: input.instructions + "\n\n" + input.payload,
                schema: input.schema, valid: valid, authorizeDispatch: valid)
        }
        throw Failure.denied
    }
}

@MainActor package struct IntelligenceSearch {
    let mode: PublicWebSearchMode
    let credential: PublicWebSearchCredential?
    let transport: any PublicWebSearchTransport
    let confirm: @MainActor (Workspace.PublicWebSearchApproval) -> Bool
    let current: @MainActor () -> Bool

    package init(mode: PublicWebSearchMode = .keyless, credential: PublicWebSearchCredential? = nil,
                 transport: any PublicWebSearchTransport = PublicWebSearchHTTP(),
                 current: @escaping @MainActor () -> Bool = { true },
                 confirm: @escaping @MainActor (Workspace.PublicWebSearchApproval) -> Bool) {
        self.mode = mode
        self.credential = credential
        self.transport = transport
        self.current = current
        self.confirm = confirm
    }
}
