import Foundation
import Testing
@testable import MainCore

struct ModelBudgetPresentationTests {
    private let t0 = ISO8601DateFormatter().date(from: "2026-12-27T23:59:59Z")!
    private let estimate = ModelUsageEstimate(inputBound: 40, outputBound: 60, price: .free)

    @Test func deterministicNumberAndMoneyFormattingDoesNotConflateUnknownAndZero() {
        #expect(ModelBudgetFormat.count(nil) == "—")
        #expect(ModelBudgetFormat.count(-1) == "—")
        #expect(ModelBudgetFormat.count(0) == "0")
        #expect(ModelBudgetFormat.count(1_234_567) == "1\u{202F}234\u{202F}567")
        #expect(ModelBudgetFormat.count(.max) == "9\u{202F}223\u{202F}372\u{202F}036\u{202F}854\u{202F}775\u{202F}807")
        #expect(ModelBudgetFormat.dollars(nil) == "—")
        #expect(ModelBudgetFormat.dollars(0) == "$0")
        #expect(ModelBudgetFormat.dollars(1) == "$0.000001")
        #expect(ModelBudgetFormat.dollars(1_250_000) == "$1.25")
        #expect(ModelBudgetMeter(used: 0, limit: 0).fraction == 1)
        #expect(ModelBudgetMeter(used: .max, limit: 1).fraction == 1)
        #expect(ModelBudgetMeter(used: .max, limit: 1).remaining == 0)
        #expect(ModelBudgetMeter(used: .max, limit: 1).exceeded)
        let inherited = ModelBudgetMeter(used: 7, limit: nil, remainingOverride: 3)
        #expect(inherited.fraction == nil && inherited.remaining == 3)
    }

    @Test func presetChangesOnlyUnsavedRequestAndTokenCeilings() throws {
        var state = ModelBudgetState()
        let custom = ModelBudgetPolicy(cloudEnabled: false,
            limits: .init(daily: .init(requests: 9, tokens: 80, costMicros: 42),
                          monthly: .init(requests: 13, tokens: 100, costMicros: 81)))
        try state.setPolicy(custom, contour: .engineering)
        let module = ModelModuleBudgetLimits(daily: .init(requests: 1))
        try state.setModuleLimits(module, contour: .engineering, module: .engineering, expected: nil)
        let frozen = state
        let light = ModelBudgetPreset.light.draft(from: custom, contour: .engineering)
        let intensive = ModelBudgetPreset.intensive.draft(from: custom, contour: .engineering)
        #expect(light.limits.daily.requests == 3 && intensive.limits.daily.requests == 20)
        #expect(light.limits.monthly.tokens == 300_000 && intensive.limits.monthly.tokens == 2_000_000)
        #expect(light.cloudEnabled == false && intensive.cloudEnabled == false)
        #expect(light.limits.daily.costMicros == 42 && intensive.limits.monthly.costMicros == 81)
        #expect(state == frozen)
        try state.setPolicy(light, contour: .engineering)
        #expect(state.moduleLimits(contour: .engineering, module: .engineering) == module)
        #expect(state.ledger.totals(contour: .engineering, at: t0).requests == 0)
        try state.setPolicy(custom, contour: .engineering)
        #expect(state == frozen)
    }

    @Test func cardsReflectPendingActualCapsAndBothUTCPeriods() throws {
        var state = ModelBudgetState()
        try state.setPolicy(.init(cloudEnabled: true, limits: .init(
            daily: .init(requests: 3, tokens: 300, costMicros: 0),
            monthly: .init(requests: 2, tokens: 150, costMicros: 0))), contour: .personal)
        try state.setModuleLimits(.init(monthly: .init(requests: 1)), contour: .personal, module: .chat, expected: nil)
        let ticket = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
        var display = ModelBudgetDashboard.make(state: state, contour: .personal, at: t0)
        #expect(display.status == .open && display.today.tokens.used == 100)
        #expect(display.today.totals.pendingRequests == 1 && display.today.totals.unknownTokenRequests == 1)
        #expect(display.effectiveRemainingRequests == 1 && display.effectiveRemainingTokens == 50)
        let module = try #require(ModelBudgetDashboard.module(state: state, contour: .personal, module: .chat, at: t0, monthly: true))
        #expect(module.requests.remaining == 0 && module.tokens.limit == nil && module.tokens.remaining == 50)
        try state.finish(ticket: ticket, usage: .init(inputTokens: 10, outputTokens: 20), unexpectedBilling: false)
        display = ModelBudgetDashboard.make(state: state, contour: .personal, at: t0)
        #expect(display.today.tokens.used == 30 && display.today.totals.pendingRequests == 0)
        #expect(display.today.totals.unknownTokenRequests == 0 && display.today.totals.unknownCostRequests == 1)
        #expect(display.today.tokens.remaining == 270 && display.effectiveRemainingTokens == 120)
        _ = try state.reserve(estimate: estimate, module: .planning, contour: .personal, at: t0.addingTimeInterval(1))
        display = ModelBudgetDashboard.make(state: state, contour: .personal, at: t0.addingTimeInterval(1))
        #expect(display.status == .exhausted && display.today.requests.remaining == 2 &&
            display.month.requests.remaining == 0 && display.effectiveRemainingRequests == 0)
        #expect(ModelBudgetDashboard.make(state: state, contour: .engineering, at: t0).status == .disabled)
    }

    @Test func billingIncidentAndClockRollbackNeverLookAvailable() throws {
        var state = ModelBudgetState()
        let ticket = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
        #expect(ModelBudgetDashboard.make(state: state, contour: .personal, at: t0.addingTimeInterval(-1)).status == .unavailable)
        try state.finish(ticket: ticket, usage: .init(costMicros: 12), unexpectedBilling: true)
        let view = ModelBudgetDashboard.make(state: state, contour: .personal, at: t0)
        #expect(view.status == .billingBlocked && view.effectiveRemainingRequests == 0 && view.effectiveRemainingTokens == 0)
        #expect(ModelBudgetFormat.dollars(view.today.totals.chargedMicros) == "$0.000012")
    }
}
