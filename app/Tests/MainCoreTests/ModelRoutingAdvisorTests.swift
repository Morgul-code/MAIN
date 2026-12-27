import Foundation
import Testing
@testable import MainCore

struct ModelRoutingAdvisorTests {
    private func row(_ name: String, local: Bool, available: Bool = true, price: ModelPrice? = nil,
                     context: Int64 = 8192, output: Int64 = 2048,
                     capabilities: Set<ModelCapability> = [.text, .streaming, .code], rank: Int = 0,
                     provider: String? = nil) -> ModelRouteInventoryItem {
        let c = ModelRouteCandidate(id: .init(provider: provider ?? (local ?
            ModelRoutingAdvisor.localProvider : ModelRoutingAdvisor.openRouterProvider), model: name),
            isLocal: local, available: available, capabilities: capabilities, contextLimit: context,
            price: price ?? (local ? .onDevice : .free), quality: rank)
        return .init(candidate: c, displayName: name, outputLimit: output)
    }

    private func plan(contour: IntelligenceContour = .personal, workload: ModelWorkload = .conversation,
                      complexity: ModelComplexity = .difficult, allow: Bool = true, forceLocal: Bool = false,
                      input: Int64 = 1000, output: Int64 = 256,
                      capability: RouteCapability = .ordinary) -> ModelRoutePlan {
        .init(contour: contour, workload: workload, complexity: complexity,
              permitCloudRecommendation: allow, forceLocal: forceLocal, inputTokens: input,
              outputTokens: output, capability: capability)
    }

    @Test func privacyAndRoutineKeepLocalAndComplexUsesVerifiedFree() {
        let inventory = [row("owner-local", local: true), row("verified-free", local: false)]
        let budget = ModelBudgetState()
        #expect(ModelRoutingAdvisor.preview(plan(allow: false), inventory: inventory, budget: budget).item?.candidate.isLocal == true)
        #expect(ModelRoutingAdvisor.preview(plan(forceLocal: true), inventory: inventory, budget: budget).cloudStatus == .localOnly)
        #expect(ModelRoutingAdvisor.preview(plan(workload: .memory), inventory: inventory, budget: budget).item?.candidate.isLocal == true)
        #expect(ModelRoutingAdvisor.preview(plan(complexity: .simple), inventory: inventory, budget: budget).reason == .routineLocal)
        #expect(ModelRoutingAdvisor.preview(plan(), inventory: inventory, budget: budget).item?.candidate.id.model == "verified-free")
        #expect(budget.ledger.totals(contour: .personal, at: Date()).requests == 0)
    }

    @Test func engineeringBudgetDenyCannotConsumePersonalOrProposePaid() throws {
        let inventory = [row("free", local: false), row("local", local: true),
                         row("paid", local: false, price: .metered(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1), rank: 50),
                         row("unknown", local: false, price: .unknown, rank: 100),
                         row("untrusted", local: false, rank: 200, provider: "external")]
        var budget = ModelBudgetState()
        let engineering = plan(contour: .engineering, workload: .coding)
        let denied = ModelRoutingAdvisor.preview(engineering, inventory: inventory, budget: budget)
        #expect(denied.cloudStatus == .budgetDenied && denied.item?.candidate.isLocal == true)
        let cap = ModelBudgetCap(requests: 1, tokens: 10_000, costMicros: 10_000)
        try budget.setPolicy(.init(cloudEnabled: true, limits: .init(daily: cap, monthly: cap)), contour: .engineering)
        let allowed = ModelRoutingAdvisor.preview(engineering, inventory: inventory, budget: budget)
        #expect(allowed.reason == .engineeringCloud && allowed.item?.candidate.id.model == "free")
        #expect(allowed.estimatedCostMicros == 0)
        let reserve = try budget.reserve(estimate: .init(inputBound: 20, outputBound: 20, price: .free), module: .engineering, contour: .engineering)
        try budget.finish(ticket: reserve, usage: .init(), unexpectedBilling: false)
        #expect(ModelRoutingAdvisor.preview(engineering, inventory: inventory, budget: budget).cloudStatus == .budgetDenied)
        #expect(ModelRoutingAdvisor.preview(plan(), inventory: inventory, budget: budget).item?.candidate.id.model == "free")
        #expect(budget.ledger.totals(contour: .personal, at: Date()).requests == 0)
    }

    @Test func requirementsAndStaleOrUnsupportedInventoryNeverAdvertiseARoute() {
        let inventory = [row("local", local: true, context: 4096, output: 512),
                         row("stale", local: false, available: false, rank: 100),
                         row("tool", local: false, capabilities: [.text, .tools]),
                         row("plain", local: false, capabilities: [.text, .streaming, .code])]
        let budget = ModelBudgetState()
        #expect(ModelRoutingAdvisor.preview(plan(capability: .toolProposal), inventory: inventory, budget: budget).item?.candidate.id.model == "tool")
        #expect(ModelRoutingAdvisor.preview(plan(forceLocal: true, capability: .toolProposal), inventory: inventory, budget: budget).item == nil)
        #expect(ModelRoutingAdvisor.preview(plan(capability: .image), inventory: inventory, budget: budget).item == nil)
        #expect(ModelRoutingAdvisor.preview(plan(input: 5000, output: 1000), inventory: inventory, budget: budget).item?.candidate.id.model == "plain")
        #expect(ModelRoutingAdvisor.preview(plan(input: Int64.max), inventory: inventory, budget: budget).item == nil)
        #expect(ModelRoutingAdvisor.preview(plan(), inventory: [inventory[1]], budget: budget).cloudStatus == .noVerifiedCatalog)
        #expect(ModelRoutingAdvisor.preview(plan(), inventory: inventory, budget: nil).cloudStatus == .noBudget)
        #expect(ModelRoutingAdvisor.preview(plan(), inventory: inventory + [inventory[0]], budget: budget).item == nil)
    }
    @Test func modulePreviewMatchesTrustedDispatchRatherThanPromptTopic() throws {
        let catalog = [row("free", local: false, capabilities: [.text, .streaming, .code, .tools])]
        var budget = ModelBudgetState()
        try budget.setModuleLimits(.init(daily: .init(requests: 0)), contour: .personal,
                                   module: .planning, expected: nil)
        #expect(ModelRoutingAdvisor.preview(plan(workload: .planning), inventory: catalog,
            budget: budget).item?.candidate.id.model == "free")
        #expect(ModelRoutingAdvisor.preview(plan(workload: .planning, capability: .toolProposal),
            inventory: catalog, budget: budget).cloudStatus == .budgetDenied)
        try budget.setModuleLimits(.init(daily: .init(requests: 0)), contour: .personal,
                                   module: .chat, expected: nil)
        #expect(ModelRoutingAdvisor.preview(plan(workload: .planning),
            inventory: catalog, budget: budget).cloudStatus == .budgetDenied)
        #expect(budget.ledger.totals(contour: .personal, at: Date()).requests == 0)
    }

}
