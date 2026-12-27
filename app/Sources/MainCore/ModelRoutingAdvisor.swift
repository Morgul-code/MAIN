import Foundation

/// A planning-only input. Never reads the current draft or personal memory.
/// Input tokens include system instructions and history; the provider still
/// validates its own actual serialized request and reserves its real estimate.
package struct ModelRoutePlan: Equatable, Sendable {
    package let contour: IntelligenceContour
    package let workload: ModelWorkload
    package let complexity: ModelComplexity
    package let permitCloudRecommendation: Bool
    package let forceLocal: Bool
    package let inputTokens: Int64
    package let outputTokens: Int64
    package let capability: RouteCapability
    package init(contour: IntelligenceContour, workload: ModelWorkload, complexity: ModelComplexity,
                 permitCloudRecommendation: Bool, forceLocal: Bool,
                 inputTokens: Int64, outputTokens: Int64, capability: RouteCapability = .ordinary) {
        self.contour = contour; self.workload = workload; self.complexity = complexity
        self.permitCloudRecommendation = permitCloudRecommendation; self.forceLocal = forceLocal
        self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.capability = capability
    }
    package var requiresLocal: Bool {
        forceLocal || !permitCloudRecommendation || workload == .memory
    }
}

package enum RouteCapability: String, CaseIterable, Sendable {
    case ordinary, toolProposal, image
    fileprivate var required: Set<ModelCapability> {
        switch self {
        case .ordinary: [.text, .streaming]
        case .toolProposal: [.text, .tools]
        case .image: [.images]
        }
    }
}

/// No credentials, account IDs, model output or owner data. Candidates must be
/// obtained from actual provider adapters, not an LLM-generated catalog.
package struct ModelRouteInventoryItem: Equatable, Sendable {
    package let candidate: ModelRouteCandidate
    package let displayName: String
    package let outputLimit: Int64
    package let currentlySelected: Bool
    package init(candidate: ModelRouteCandidate, displayName: String, outputLimit: Int64,
                 currentlySelected: Bool = false) {
        self.candidate = candidate; self.displayName = displayName
        self.outputLimit = outputLimit; self.currentlySelected = currentlySelected
    }
}

package enum ModelRouteCloudStatus: String, Sendable {
    case available, localOnly, noVerifiedCatalog, noBudget, budgetDenied
}

package enum ModelRouteRecommendationReason: String, Sendable {
    case privacy, routineLocal, engineeringCloud, complexCloud, localAlternative, cloudAlternative
}

package struct ModelRouteRecommendation: Equatable, Sendable {
    package let item: ModelRouteInventoryItem?
    package let reason: ModelRouteRecommendationReason?
    package let cloudStatus: ModelRouteCloudStatus
    package let numberOfEligibleModels: Int
    package let estimatedCostMicros: Int64?
}

package enum ModelRoutingAdvisor {
    package static let localProvider = "ollama-local"
    package static let openRouterProvider = "openrouter"

    /// A preview is not permission and never reserves persistent capacity,
    /// dispatches, selects a provider or triggers fallback. All checks must
    /// be repeated by dispatch using the actual payload. Paid candidates are
    /// excluded even if an app budget has been configured.
    package static func preview(_ plan: ModelRoutePlan, inventory: [ModelRouteInventoryItem],
                                budget: ModelBudgetState?, at: Date = Date()) -> ModelRouteRecommendation {
        let valid = plan.inputTokens >= 0 && plan.outputTokens > 0 &&
            plan.inputTokens <= 10_000_000 && plan.outputTokens <= 2048 &&
            Set(inventory.map { $0.candidate.id }).count == inventory.count
        let cloud: ModelRouteCloudStatus
        if plan.requiresLocal { cloud = .localOnly }
        else if !inventory.contains(where: {
            !$0.candidate.isLocal && $0.candidate.available &&
                $0.candidate.price == .free && $0.candidate.id.provider == openRouterProvider
        }) { cloud = .noVerifiedCatalog }
        else if var copy = budget, valid {
            // Simulate only on a discarded value copy; owner journal unchanged.
            let module: ModelUsageModule = plan.contour == .engineering ? .engineering :
                (plan.workload == .planning || plan.capability == .toolProposal) ? .planning : .chat
            let estimate = ModelUsageEstimate(inputBound: plan.inputTokens, outputBound: plan.outputTokens, price: .free)
            cloud = (try? copy.reserve(estimate: estimate, module: module, contour: plan.contour, at: at)) == nil
                ? .budgetDenied : .available
        } else { cloud = .noBudget }

        let request = ModelRouteRequest(contour: plan.contour, workload: plan.workload,
            complexity: plan.complexity, privacy: cloud == .available ? .reviewedCloud : .localOnly,
            capabilities: plan.capability.required, inputBound: plan.inputTokens, outputBound: plan.outputTokens)
        guard valid else {
            return .init(item: nil, reason: nil, cloudStatus: cloud, numberOfEligibleModels: 0, estimatedCostMicros: nil)
        }
        let candidates = inventory.filter { item in
            let c = item.candidate
            return item.outputLimit >= plan.outputTokens &&
                ((c.isLocal && c.id.provider == localProvider && c.price == .onDevice) ||
                 (!c.isLocal && c.id.provider == openRouterProvider && c.price == .free && cloud == .available))
        }
        // Count actually eligible candidates through the same deterministic
        // policy, not merely rows displayed from the catalog.
        let eligible = candidates.filter {
            if case .selected = ModelRouter.choose(request: request, candidates: [$0.candidate]) { return true }
            return false
        }
        let decision = ModelRouter.choose(request: request, candidates: eligible.map(\.candidate))
        guard case .selected(let chosen) = decision,
              let item = eligible.first(where: { $0.candidate.id == chosen.id }) else {
            return .init(item: nil, reason: nil, cloudStatus: cloud,
                         numberOfEligibleModels: eligible.count, estimatedCostMicros: nil)
        }
        let reason: ModelRouteRecommendationReason
        if chosen.isLocal {
            if plan.requiresLocal { reason = .privacy }
            else if plan.complexity == .simple { reason = .routineLocal }
            else { reason = .localAlternative }
        } else {
            if plan.complexity == .simple { reason = .cloudAlternative }
            else if plan.contour == .engineering { reason = .engineeringCloud }
            else { reason = .complexCloud }
        }
        return .init(item: item, reason: reason, cloudStatus: cloud, numberOfEligibleModels: eligible.count,
                     estimatedCostMicros: chosen.price.ceilingMicros(input: plan.inputTokens, output: plan.outputTokens))
    }
}
