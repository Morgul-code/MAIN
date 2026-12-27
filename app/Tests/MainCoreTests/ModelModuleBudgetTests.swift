import Foundation
import Testing
@testable import MainCore

struct ModelModuleBudgetTests {
    private let t0 = ISO8601DateFormatter().date(from: "2026-12-27T23:59:59Z")!
    private let estimate = ModelUsageEstimate(inputBound: 40, outputBound: 60, price: .free)
    private func policy(_ requests: Int64, tokens: Int64 = 10_000) -> ModelBudgetPolicy {
        let cap = ModelBudgetCap(requests: requests, tokens: tokens, costMicros: 0)
        return .init(cloudEnabled: true, limits: .init(daily: cap, monthly: cap))
    }

    @Test func exhaustionIsAtomicByModuleAndContourWithoutCrossContourSubstitution() throws {
        var state = ModelBudgetState()
        try state.setPolicy(policy(2), contour: .personal)
        try state.setPolicy(policy(3), contour: .engineering)
        let chat = ModelModuleBudgetLimits(daily: .init(requests: 1), monthly: .init(requests: 2))
        try state.setModuleLimits(chat, contour: .personal, module: .chat, expected: nil)
        let first = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
        let frozen = state
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
        }
        #expect(state == frozen)
        let other = try state.reserve(estimate: estimate, module: .planning, contour: .personal, at: t0)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try state.reserve(estimate: estimate, module: .career, contour: .personal, at: t0)
        }
        let independent = try state.reserve(estimate: estimate, module: .engineering, contour: .engineering, at: t0)
        try state.finish(ticket: first, usage: .init(inputTokens: 10, outputTokens: 20), unexpectedBilling: false)
        try state.finish(ticket: other, usage: .init(), unexpectedBilling: false)
        try state.finish(ticket: independent, usage: .init(), unexpectedBilling: false)
        let usage = try #require(state.moduleUsage(contour: .personal, module: .chat, at: t0))
        #expect(usage.totals.requests == 1 && usage.totals.chargedTokens == 30 && usage.remainingRequests == 0)
        #expect(state.ledger.totals(contour: .personal, at: t0).requests == 2)
        #expect(state.ledger.totals(contour: .engineering, at: t0).requests == 1)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try state.reserve(estimate: .init(inputBound: 1, outputBound: 1,
                price: .metered(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1)),
                module: .engineering, contour: .engineering, at: t0)
        }
        #expect(throws: ModelBudgetError.invalid) {
            try state.setModuleLimits(chat, contour: .personal, module: .engineering, expected: nil)
        }
    }

    @Test func monthlyAndDailyCapsReuseSamePendingReserveAfterCodecRestart() throws {
        var state = ModelBudgetState()
        let module = ModelModuleBudgetLimits(daily: .init(tokens: 100), monthly: .init(tokens: 150))
        try state.setModuleLimits(module, contour: .personal, module: .chat, expected: nil)
        let ticket = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
        let encoded = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(ModelBudgetState.self, from: encoded)
        #expect(state.moduleLimits(contour: .personal, module: .chat) == module)
        let pending = try #require(state.moduleUsage(contour: .personal, module: .chat, at: t0))
        #expect(pending.totals.pendingRequests == 1 && pending.remainingTokens == 0)
        let tomorrow = t0.addingTimeInterval(1)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: tomorrow)
        }
        // A measured result releases only the actually reported part.
        try state.finish(ticket: ticket, usage: .init(inputTokens: 20), unexpectedBilling: false)
        #expect(state.ledger.totals(contour: .personal, module: .chat, at: t0).chargedTokens == 80)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: tomorrow)
        }
        _ = try state.reserve(estimate: .init(inputBound: 20, outputBound: 50, price: .free),
                              module: .chat, contour: .personal, at: tomorrow)
        #expect(state.moduleUsage(contour: .personal, module: .chat, at: tomorrow, monthly: true)?.remainingTokens == 0)
        #expect(throws: ModelBudgetError.clockMovedBackward) {
            _ = try state.reserve(estimate: estimate, module: .planning, contour: .personal, at: t0)
        }
        #expect(state.moduleUsage(contour: .personal, module: .planning, at: t0)?.remainingRequests == 0)
        let january = ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z")!
        _ = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: january)
        #expect(state.ledger.totals(contour: .personal, module: .chat, at: january, monthly: true).requests == 1)
    }

    @Test func stalePolicyAndMalformedMigrationCannotEraseExistingCaps() throws {
        var state = ModelBudgetState()
        let zero = ModelModuleBudgetLimits(daily: .init(requests: 0))
        let replacement = ModelModuleBudgetLimits(monthly: .init(tokens: 50))
        try state.setModuleLimits(zero, contour: .personal, module: .chat, expected: nil)
        #expect(throws: ModelBudgetError.stalePolicy) {
            try state.setModuleLimits(nil, contour: .personal, module: .chat, expected: nil)
        }
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
        }
        #expect(throws: ModelBudgetError.invalid) {
            try state.setModuleLimits(.init(daily: .init(tokens: -1)), contour: .personal, module: .chat, expected: zero)
        }
        try state.setModuleLimits(replacement, contour: .personal, module: .chat, expected: zero)
        let encoded = try JSONEncoder().encode(state)
        let original = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let records = try #require(original["modulePolicies"] as? [[String: Any]])
        #expect(records.count == 1)

        var old = original; old.removeValue(forKey: "modulePolicies")
        let migrated = try JSONDecoder().decode(ModelBudgetState.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(migrated.moduleLimits(contour: .personal, module: .chat) == nil)
        #expect(migrated.policy(.personal) == state.policy(.personal))
        var variants: [[String: Any]] = []
        var null = original; null["modulePolicies"] = NSNull(); variants.append(null)
        var duplicate = original; duplicate["modulePolicies"] = records + records; variants.append(duplicate)
        var wrong = original; var wrongRecord = records[0]; wrongRecord["module"] = "engineering"; wrong["modulePolicies"] = [wrongRecord]; variants.append(wrong)
        var negative = original; var negativeRecord = records[0]
        negativeRecord["limits"] = ["daily": ["requests": -1], "monthly": [:]]
        negative["modulePolicies"] = [negativeRecord]; variants.append(negative)
        var nullCap = original; var nullRecord = records[0]
        nullRecord["limits"] = ["daily": ["requests": NSNull()], "monthly": ["tokens": 50]]
        nullCap["modulePolicies"] = [nullRecord]; variants.append(nullCap)
        for malformed in variants {
            #expect(throws: (any Error).self) {
                _ = try JSONDecoder().decode(ModelBudgetState.self, from: JSONSerialization.data(withJSONObject: malformed))
            }
        }
        try state.setModuleLimits(nil, contour: .personal, module: .chat, expected: replacement)
        #expect(state.moduleLimits(contour: .personal, module: .chat) == nil)
        _ = try state.reserve(estimate: estimate, module: .chat, contour: .personal, at: t0)
    }
}
