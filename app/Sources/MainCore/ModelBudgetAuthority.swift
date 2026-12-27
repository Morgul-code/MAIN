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

package struct ModelModuleBudgetUsage: Equatable, Sendable {
    package let totals: ModelBudgetTotals
    /// The lower of remaining contour and module limits. These are local
    /// app caps, not the account's remaining provider quota.
    package let remainingRequests: Int64
    package let remainingTokens: Int64
}

package struct ModelBudgetState: Codable, Equatable, Sendable {
    package private(set) var personal: ModelBudgetPolicy = .personal
    package private(set) var engineering: ModelBudgetPolicy = .engineering
    package private(set) var ledger = ModelBudgetLedger()
    // Unexpected paid billing is a safety incident, not merely a used-up
    // budget. Editing the monetary limits or changing keys cannot reenable
    // cloud dispatch for this profile.
    package private(set) var unexpectedCost = false

    private struct ModulePolicy: Codable, Equatable, Sendable {
        let contour: IntelligenceContour
        let module: ModelUsageModule
        let limits: ModelModuleBudgetLimits
        var valid: Bool {
            (contour == .engineering) == (module == .engineering) &&
                limits.valid && !limits.isEmpty
        }
        var key: String { contour.rawValue + "." + module.rawValue }
    }
    private var modulePolicies: [ModulePolicy] = []

    package init() {}
    private enum CodingKeys: String, CodingKey { case personal, engineering, ledger, unexpectedCost, modulePolicies }

    /// Older encrypted replicas had no modulePolicies field. Only actual
    /// absence migrates to no additional caps. A null, malformed, duplicate,
    /// mismatched or negative policy cannot silently disable an existing cap.
    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        personal = try c.decode(ModelBudgetPolicy.self, forKey: .personal)
        engineering = try c.decode(ModelBudgetPolicy.self, forKey: .engineering)
        ledger = try c.decode(ModelBudgetLedger.self, forKey: .ledger)
        unexpectedCost = try c.decode(Bool.self, forKey: .unexpectedCost)
        modulePolicies = c.contains(.modulePolicies) ?
            try c.decode([ModulePolicy].self, forKey: .modulePolicies) : []
        guard personal.valid, engineering.valid, ledger.validFreeProfile,
              unexpectedCost || !ledger.hasPositiveReportedCost,
              modulePolicies.count <= ModelUsageModule.allCases.count,
              Set(modulePolicies.map(\.key)).count == modulePolicies.count,
              modulePolicies.allSatisfy(\.valid)
        else { throw ModelBudgetError.invalid }
    }

    package func policy(_ contour: IntelligenceContour) -> ModelBudgetPolicy {
        contour == .personal ? personal : engineering
    }

    package mutating func setPolicy(_ policy: ModelBudgetPolicy, contour: IntelligenceContour) throws {
        guard policy.valid else { throw ModelBudgetError.invalid }
        if contour == .personal { personal = policy } else { engineering = policy }
    }

    package static func modules(for contour: IntelligenceContour) -> [ModelUsageModule] {
        ModelUsageModule.allCases.filter { (contour == .engineering) == ($0 == .engineering) }
    }

    package func moduleLimits(contour: IntelligenceContour, module: ModelUsageModule) -> ModelModuleBudgetLimits? {
        modulePolicies.first { $0.contour == contour && $0.module == module }?.limits
    }

    /// Exact expected policy prevents an editor opened earlier from
    /// overwriting a newer owner's module configuration. Empty is removal;
    /// removing a cap never modifies parent contour or billing policy.
    package mutating func setModuleLimits(_ limits: ModelModuleBudgetLimits?,
                                         contour: IntelligenceContour, module: ModelUsageModule,
                                         expected: ModelModuleBudgetLimits?) throws {
        guard Self.modules(for: contour).contains(module), limits?.valid ?? true
        else { throw ModelBudgetError.invalid }
        guard moduleLimits(contour: contour, module: module) == expected
        else { throw ModelBudgetError.stalePolicy }
        modulePolicies.removeAll { $0.contour == contour && $0.module == module }
        if let limits, !limits.isEmpty {
            modulePolicies.append(.init(contour: contour, module: module, limits: limits))
        }
        modulePolicies.sort { $0.key < $1.key }
    }

    package func moduleUsage(contour: IntelligenceContour, module: ModelUsageModule,
                            at: Date = Date(), monthly: Bool = false) -> ModelModuleBudgetUsage? {
        guard Self.modules(for: contour).contains(module) else { return nil }
        let parent = policy(contour)
        let parentCap = monthly ? parent.limits.monthly : parent.limits.daily
        let child = moduleLimits(contour: contour, module: module)
        let childCap = monthly ? child?.monthly : child?.daily
        let total = ledger.totals(contour: contour, at: at, monthly: monthly)
        let own = ledger.totals(contour: contour, module: module, at: at, monthly: monthly)
        let allowed = !unexpectedCost && parent.cloudEnabled && parent.valid &&
            !total.saturated && !own.saturated && total.chargedMicros == 0 && ledger.hasUsableCapacity(at: at)
        func remaining(_ used: Int64, _ cap: Int64?) -> Int64 {
            guard let cap else { return .max }
            return max(0, cap - min(cap, used))
        }
        return .init(totals: own,
            remainingRequests: allowed ? min(remaining(total.requests, parentCap.requests),
                                             remaining(own.requests, childCap?.requests)) : 0,
            remainingTokens: allowed ? min(remaining(total.chargedTokens, parentCap.tokens),
                                           remaining(own.chargedTokens, childCap?.tokens)) : 0)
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
        return try ledger.reserve(estimate: estimate, module: module, contour: contour, limits: limits,
                                   moduleLimits: moduleLimits(contour: contour, module: module), at: at)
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
