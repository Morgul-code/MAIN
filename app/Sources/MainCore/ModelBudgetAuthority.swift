import Foundation

/// Device-local owner policy, not provider quotas. Positive monetary ceilings
/// only reserve future configuration; OpenRouter remains free-only.
package struct ModelBudgetPolicy: Codable, Equatable, Sendable {
    package let cloudEnabled: Bool
    package let limits: ModelBudgetLimits

    package init(cloudEnabled: Bool, limits: ModelBudgetLimits) {
        self.cloudEnabled = cloudEnabled; self.limits = limits
    }
    package static let personal = Self(cloudEnabled: true,
        limits: .init(daily: .init(requests: 50, tokens: 500_000, costMicros: 0),
                      monthly: .init(requests: 1_000, tokens: 10_000_000, costMicros: 0)))
    package static let engineering = Self(cloudEnabled: false,
        limits: .init(daily: .init(requests: 10, tokens: 100_000, costMicros: 0),
                      monthly: .init(requests: 100, tokens: 1_000_000, costMicros: 0)))

    var valid: Bool {
        let all = [limits.daily, limits.monthly].flatMap { [$0.requests, $0.tokens, $0.costMicros] }
        // Every cloud contour must have finite ceilings. A zero ceiling
        // disables that category (zero money allows verified free calls).
        return all.allSatisfy { $0.map { $0 >= 0 } ?? false }
    }
}

package struct ModelBudgetState: Codable, Equatable, Sendable {
    package private(set) var personal: ModelBudgetPolicy = .personal
    package private(set) var engineering: ModelBudgetPolicy = .engineering
    package private(set) var ledger = ModelBudgetLedger()
    // Unexpected paid billing is a safety incident, not merely a used-up
    // budget. Editing the monetary limits or changing keys cannot reenable
    // cloud dispatch for this profile.
    package private(set) var unexpectedCost = false

    package init() {}
    package func policy(_ contour: IntelligenceContour) -> ModelBudgetPolicy {
        contour == .personal ? personal : engineering
    }

    package mutating func setPolicy(_ policy: ModelBudgetPolicy, contour: IntelligenceContour) throws {
        guard policy.valid else { throw ModelBudgetError.invalid }
        if contour == .personal { personal = policy } else { engineering = policy }
    }

    package mutating func reserve(estimate: ModelUsageEstimate, module: ModelUsageModule,
                                  contour: IntelligenceContour, at: Date = Date()) throws -> ModelBudgetTicket {
        let policy = policy(contour)
        guard !unexpectedCost, policy.cloudEnabled, policy.valid,
              estimate.price == .free,
              (contour == .engineering) == (module == .engineering) else {
            throw ModelBudgetError.exhausted
        }
        let limits = ModelBudgetLimits(
            daily: .init(requests: policy.limits.daily.requests, tokens: policy.limits.daily.tokens, costMicros: 0),
            monthly: .init(requests: policy.limits.monthly.requests, tokens: policy.limits.monthly.tokens, costMicros: 0))
        return try ledger.reserve(estimate: estimate, module: module, contour: contour, limits: limits, at: at)
    }

    package mutating func finish(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                                 unexpectedBilling: Bool) throws {
        try ledger.finish(ticket: ticket, usage: usage)
        if unexpectedBilling || (usage.costMicros ?? 0) > 0 { unexpectedCost = true }
    }
}

/// Reserve and settle must each durably commit, in this order, without await.
/// Transport is deliberately outside this interface. Workspace implements it
/// with its existing authenticated encryption, not a plaintext sidecar.
@MainActor package protocol ModelBudgetAuthority: AnyObject {
    func reserveModelCall(estimate: ModelUsageEstimate, module: ModelUsageModule,
                          contour: IntelligenceContour) throws -> ModelBudgetTicket
    func finishModelCall(ticket: ModelBudgetTicket, usage: ModelUsageActual,
                         unexpectedBilling: Bool) throws
}
