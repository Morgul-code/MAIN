import Foundation
import Testing
@testable import MainCore

private let local = ModelRouteCandidate(id: .init(provider: "local", model: "fixture-local"),
    isLocal: true, available: true, capabilities: [.text, .streaming], contextLimit: 1000, price: .onDevice)
private let free = ModelRouteCandidate(id: .init(provider: "cloud", model: "fixture-free"),
    isLocal: false, available: true, capabilities: [.text, .tools, .code], contextLimit: 3000, price: .free)
private let paid = ModelRouteCandidate(id: .init(provider: "cloud", model: "fixture-paid"),
    isLocal: false, available: true, capabilities: [.text, .tools, .code], contextLimit: 3000,
    price: .metered(inputMicrosPerMillion: 1_000_000, outputMicrosPerMillion: 2_000_000), quality: 100)

private func route(privacy: ModelPrivacy = .reviewedCloud, complexity: ModelComplexity = .difficult,
                   workload: ModelWorkload = .analysis, capabilities: Set<ModelCapability> = [.text],
                   input: Int64 = 20, selected: ModelRouteIdentity? = nil,
                   paidPrice: ModelPrice? = nil, fallback: Bool = false,
                   candidates: [ModelRouteCandidate] = [local, free, paid]) -> ModelRouteDecision {
    ModelRouter.choose(request: .init(contour: .personal, workload: workload,
        complexity: complexity, privacy: privacy, capabilities: capabilities,
        inputBound: input, outputBound: 20, selected: selected,
        approvedPaidPrice: paidPrice, allowLocalFallback: fallback), candidates: candidates)
}

struct ModelRoutingTests {
    @Test func privacyAndCapabilitiesDetermineDestination() {
        #expect(route(privacy: .localOnly) == .selected(local))
        #expect(route(privacy: .localOnly, workload: .coding) == .unavailable)
        #expect(route(complexity: .simple) == .selected(local))
        #expect(route(workload: .coding) == .selected(free))
        #expect(route(capabilities: [.streaming]) == .selected(local))
        #expect(route(input: 3_000) == .unavailable)
        #expect(route(input: .max) == .unavailable)
    }

    @Test func noImplicitPaidOrCrossProviderFallback() {
        #expect(route() == .selected(free))
        #expect(route(selected: paid.id) == .unavailable)
        #expect(route(selected: paid.id, paidPrice: .free) == .unavailable)
        #expect(route(selected: paid.id, paidPrice: paid.price) == .selected(paid))
        #expect(route(privacy: .localOnly, selected: paid.id, paidPrice: paid.price) == .unavailable)
        #expect(route(selected: paid.id, fallback: true) == .localFallback(local))
        #expect(route(selected: paid.id, fallback: true, candidates: [paid, free]) == .unavailable)
        #expect(route(candidates: [free, free]) == .unavailable)
    }

    @Test func overflowAndUnknownPricesNeverBecomeFree() {
        let unknown = ModelRouteCandidate(id: .init(provider: "cloud", model: "fixture-unknown"),
            isLocal: false, available: true, capabilities: [.text], contextLimit: 100, price: .unknown)
        #expect(route(selected: unknown.id, paidPrice: .unknown, candidates: [unknown]) == .unavailable)
        #expect(ModelPrice.unknown.ceilingMicros(input: 0, output: 0) == nil)
        #expect(ModelPrice.metered(inputMicrosPerMillion: .max, outputMicrosPerMillion: 1)
            .ceilingMicros(input: 2, output: 0) == nil)
        #expect(ModelPrice.metered(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1)
            .ceilingMicros(input: 1, output: 1) == 1)
    }
}

private func date(_ string: String) -> Date {
    ISO8601DateFormatter().date(from: string)!
}
private let estimate = ModelUsageEstimate(inputBound: 40, outputBound: 60, price: .free)
private let limits = ModelBudgetLimits(daily: .init(requests: 1, tokens: 100, costMicros: 0),
    monthly: .init(requests: 2, tokens: 200, costMicros: 0))
private let t0 = date("2026-12-27T23:59:59Z")

struct ModelBudgetLedgerTests {
    @Test func budgetsSeparateContoursAndCalendarPeriods() throws {
        var ledger = ModelBudgetLedger()
        let engine = try ledger.reserve(estimate: estimate, module: .engineering, contour: .engineering, limits: limits, at: t0)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try ledger.reserve(estimate: estimate, module: .engineering, contour: .engineering, limits: limits, at: t0)
        }
        let chat = try ledger.reserve(estimate: estimate, module: .chat, contour: .personal, limits: limits, at: t0)
        try ledger.finish(ticket: chat, usage: .init(inputTokens: 10, outputTokens: 20))
        try ledger.finish(ticket: engine, usage: .init(inputTokens: 20, outputTokens: 30))
        #expect(ledger.totals(contour: .personal, module: .chat, at: t0).chargedTokens == 30)
        #expect(ledger.totals(contour: .engineering, at: t0).chargedTokens == 50)
        let next = t0.addingTimeInterval(1)
        _ = try ledger.reserve(estimate: estimate, module: .engineering, contour: .engineering, limits: limits, at: next)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try ledger.reserve(estimate: estimate, module: .engineering, contour: .engineering, limits: limits,
                                   at: next.addingTimeInterval(86400))
        }
        let january = date("2027-01-01T00:00:00Z")
        _ = try ledger.reserve(estimate: estimate, module: .engineering, contour: .engineering, limits: limits, at: january)
        #expect(ledger.totals(contour: .engineering, at: january, monthly: true).requests == 1)
    }

    @Test func pendingUnknownTokensPersistAndCannotBeReused() throws {
        var ledger = ModelBudgetLedger()
        let ticket = try ledger.reserve(estimate: estimate, module: .chat, contour: .personal, limits: limits, at: t0)
        let encoded = try JSONEncoder().encode(ledger)
        ledger = try JSONDecoder().decode(ModelBudgetLedger.self, from: encoded)
        #expect(ledger.totals(contour: .personal, at: t0).pendingRequests == 1)
        #expect(ledger.totals(contour: .personal, at: t0).chargedTokens == 100)
        try ledger.finish(ticket: ticket, usage: .init(inputTokens: 20))
        #expect(ledger.totals(contour: .personal, at: t0).chargedTokens == 80)
        #expect(ledger.totals(contour: .personal, at: t0).unknownTokenRequests == 1)
        #expect(ledger.totals(contour: .personal, at: t0).knownInputTokens == 20)
        #expect(throws: ModelBudgetError.alreadyFinished) {
            try ledger.finish(ticket: ticket, usage: .init(inputTokens: 0, outputTokens: 0))
        }
        #expect(throws: ModelBudgetError.clockMovedBackward) {
            _ = try ledger.reserve(estimate: estimate, module: .chat, contour: .personal, limits: limits,
                                  at: t0.addingTimeInterval(-1))
        }
    }

    @Test func paidNeedsExplicitFiniteCapsAndActualOverrunStopsFurtherCalls() throws {
        var ledger = ModelBudgetLedger()
        let billed = ModelUsageEstimate(inputBound: 10, outputBound: 20, price: paid.price)
        #expect(throws: ModelBudgetError.paidWithoutMonetaryCaps) {
            _ = try ledger.reserve(estimate: billed, module: .engineering, contour: .engineering,
                                  limits: .init(daily: .init(), monthly: .init()), at: t0)
        }
        let money = ModelBudgetLimits(daily: .init(costMicros: 100), monthly: .init(costMicros: 100))
        let ticket = try ledger.reserve(estimate: billed, module: .engineering, contour: .engineering, limits: money, at: t0)
        #expect(ledger.totals(contour: .engineering, at: t0).chargedMicros == 50)
        try ledger.finish(ticket: ticket, usage: .init(inputTokens: 80, outputTokens: 100, costMicros: 10))
        #expect(ledger.totals(contour: .engineering, at: t0).chargedMicros == 280)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try ledger.reserve(estimate: billed, module: .engineering, contour: .engineering, limits: money, at: t0)
        }
        let unknown = ModelUsageEstimate(inputBound: 10, outputBound: 10, price: .unknown)
        #expect(throws: ModelBudgetError.unknownPrice) {
            _ = try ledger.reserve(estimate: unknown, module: .chat, contour: .personal, limits: money, at: t0)
        }
    }
}
