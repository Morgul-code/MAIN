import Foundation

/// Pure, read-only presentation values. The actual authority independently
/// checks durable contour/module ceilings before every generation request.
package struct ModelBudgetMeter: Equatable, Sendable {
    package let used: Int64
    package let limit: Int64?
    package let remaining: Int64

    package init(used: Int64, limit: Int64?, allowed: Bool = true, remainingOverride: Int64? = nil) {
        let nonnegativeUsed = max(0, used)
        let nonnegativeLimit = limit.map { max(0, $0) }
        self.used = nonnegativeUsed
        self.limit = nonnegativeLimit
        let numeric = nonnegativeLimit.map { max(0, $0 - min($0, nonnegativeUsed)) } ?? Int64.max
        self.remaining = allowed ? min(numeric, max(0, remainingOverride ?? numeric)) : 0
    }

    /// Nil for an inherited limit. Saturates instead of showing >100% as a
    /// misleading full-width overflow or dividing by a zero ceiling.
    package var fraction: Double? {
        guard let limit else { return nil }
        guard limit > 0 else { return 1 }
        return min(1, max(0, Double(used) / Double(limit)))
    }

    package var exceeded: Bool { limit.map { used > $0 } ?? false }
}

package enum ModelBudgetDashboardStatus: String, Sendable {
    case open, disabled, exhausted, billingBlocked, unavailable
}

package struct ModelBudgetPeriodPresentation: Equatable, Sendable {
    package let requests: ModelBudgetMeter
    package let tokens: ModelBudgetMeter
    package let totals: ModelBudgetTotals
}

package struct ModelBudgetDashboard: Equatable, Sendable {
    package let status: ModelBudgetDashboardStatus
    package let today: ModelBudgetPeriodPresentation
    package let month: ModelBudgetPeriodPresentation
    package var effectiveRemainingRequests: Int64 { min(today.requests.remaining, month.requests.remaining) }
    package var effectiveRemainingTokens: Int64 { min(today.tokens.remaining, month.tokens.remaining) }

    package static func make(state: ModelBudgetState, contour: IntelligenceContour,
                             at: Date = Date()) -> Self {
        let policy = state.policy(contour)
        let day = state.ledger.totals(contour: contour, at: at)
        let month = state.ledger.totals(contour: contour, at: at, monthly: true)
        let usable = policy.valid && !state.unexpectedCost && policy.cloudEnabled &&
            state.ledger.hasUsableCapacity(at: at) && !day.saturated && !month.saturated &&
            day.chargedMicros == 0 && month.chargedMicros == 0
        func snapshot(_ totals: ModelBudgetTotals, cap: ModelBudgetCap) -> ModelBudgetPeriodPresentation {
            .init(requests: .init(used: totals.requests, limit: cap.requests, allowed: usable),
                  tokens: .init(used: totals.chargedTokens, limit: cap.tokens, allowed: usable),
                  totals: totals)
        }
        let daily = snapshot(day, cap: policy.limits.daily)
        let monthly = snapshot(month, cap: policy.limits.monthly)
        let status: ModelBudgetDashboardStatus
        if state.unexpectedCost { status = .billingBlocked }
        else if !policy.cloudEnabled { status = .disabled }
        else if !usable { status = .unavailable }
        else if [daily.requests, daily.tokens, monthly.requests, monthly.tokens].contains(where: { $0.remaining == 0 }) {
            status = .exhausted
        } else { status = .open }
        return .init(status: status, today: daily, month: monthly)
    }

    package static func module(state: ModelBudgetState, contour: IntelligenceContour,
                               module: ModelUsageModule, at: Date = Date(), monthly: Bool = false) -> ModelBudgetPeriodPresentation? {
        guard let usage = state.moduleUsage(contour: contour, module: module, at: at, monthly: monthly) else { return nil }
        let limits = state.moduleLimits(contour: contour, module: module)
        let cap = monthly ? limits?.monthly : limits?.daily
        return .init(requests: .init(used: usage.totals.requests, limit: cap?.requests,
                                     remainingOverride: usage.remainingRequests),
                     tokens: .init(used: usage.totals.chargedTokens, limit: cap?.tokens,
                                   remainingOverride: usage.remainingTokens), totals: usage.totals)
    }
}

/// Examples of local spending ceilings, not provider plans or advertised
/// limits. Applying one returns a DRAFT policy, does not persist, enable a
/// contour, change costs or clear existing module ceilings/usage.
package enum ModelBudgetPreset: String, CaseIterable, Sendable {
    case light, balanced, intensive

    package func draft(from policy: ModelBudgetPolicy, contour: IntelligenceContour) -> ModelBudgetPolicy {
        let values: (Int64, Int64, Int64, Int64)
        switch (contour, self) {
        case (.personal, .light): values = (10, 100_000, 200, 2_000_000)
        case (.personal, .balanced): values = (50, 500_000, 1_000, 10_000_000)
        case (.personal, .intensive): values = (100, 1_000_000, 2_000, 20_000_000)
        case (.engineering, .light): values = (3, 30_000, 30, 300_000)
        case (.engineering, .balanced): values = (10, 100_000, 100, 1_000_000)
        case (.engineering, .intensive): values = (20, 200_000, 200, 2_000_000)
        }
        return .init(cloudEnabled: policy.cloudEnabled,
                     limits: .init(daily: .init(requests: values.0, tokens: values.1,
                                                costMicros: policy.limits.daily.costMicros),
                                   monthly: .init(requests: values.2, tokens: values.3,
                                                  costMicros: policy.limits.monthly.costMicros)))
    }
}

package enum ModelBudgetFormat {
    /// Deterministic grouping avoids locale-dependent abbreviations of
    /// exact token counts. Negative/unknown values never appear as zero.
    package static func count(_ value: Int64?) -> String {
        guard let value, value >= 0 else { return "—" }
        let digits = Array(String(value).reversed())
        var groups: [String] = []
        for i in stride(from: 0, to: digits.count, by: 3) {
            groups.append(String(digits[i..<min(i+3, digits.count)].reversed()))
        }
        return groups.reversed().joined(separator: "\u{202F}")
    }

    /// USD integer micro-units, preserving exact small values. This formats
    /// charged/estimated ledger amounts only, not a provider account bill.
    package static func dollars(_ micros: Int64?) -> String {
        guard let micros, micros >= 0 else { return "—" }
        let whole = micros / 1_000_000
        let fraction = micros % 1_000_000
        if fraction == 0 { return "$" + count(whole) }
        var decimals = String(repeating: "0", count: 6 - String(fraction).count) + String(fraction)
        while decimals.last == "0" { decimals.removeLast() }
        return "$" + count(whole) + "." + decimals
    }
}
