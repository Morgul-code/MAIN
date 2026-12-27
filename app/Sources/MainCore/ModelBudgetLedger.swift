import Foundation

package enum ModelUsageModule: String, Codable, Hashable, CaseIterable, Sendable {
    case chat, memory, university, career, sport, planning
    case engineering, observation, other
}

/// USD in integer micro-dollars; token counters are integer counts, not
/// provider-specific tokenizer guesses. Caps are optional, but paid usage
/// always requires both a daily and monthly monetary cap.
package struct ModelBudgetCap: Codable, Equatable, Sendable {
    package let requests: Int64?
    package let tokens: Int64?
    package let costMicros: Int64?
    package init(requests: Int64? = nil, tokens: Int64? = nil, costMicros: Int64? = nil) {
        self.requests = requests; self.tokens = tokens; self.costMicros = costMicros
    }
    fileprivate var valid: Bool {
        [requests, tokens, costMicros].compactMap { $0 }.allSatisfy { $0 >= 0 }
    }
}

package struct ModelBudgetLimits: Codable, Equatable, Sendable {
    package let daily: ModelBudgetCap
    package let monthly: ModelBudgetCap
    package init(daily: ModelBudgetCap, monthly: ModelBudgetCap) {
        self.daily = daily; self.monthly = monthly
    }
}

/// Additional limits owned by a module. Nil means the parent's contour
/// ceiling still applies; zero explicitly prevents this module from
/// dispatching that kind of request. No separate monetary authorization.
package struct ModelModuleBudgetCap: Codable, Equatable, Sendable {
    package let requests: Int64?
    package let tokens: Int64?
    package init(requests: Int64? = nil, tokens: Int64? = nil) {
        self.requests = requests; self.tokens = tokens
    }
    private enum CodingKeys: String, CodingKey { case requests, tokens }
    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requests = c.contains(.requests) ? try c.decode(Int64.self, forKey: .requests) : nil
        tokens = c.contains(.tokens) ? try c.decode(Int64.self, forKey: .tokens) : nil
        guard valid else { throw ModelBudgetError.invalid }
    }
    var valid: Bool { [requests, tokens].compactMap { $0 }.allSatisfy { $0 >= 0 } }
    var empty: Bool { requests == nil && tokens == nil }
    fileprivate var asBudgetCap: ModelBudgetCap {
        .init(requests: requests, tokens: tokens)
    }
}

package struct ModelModuleBudgetLimits: Codable, Equatable, Sendable {
    package let daily: ModelModuleBudgetCap
    package let monthly: ModelModuleBudgetCap
    package init(daily: ModelModuleBudgetCap = .init(), monthly: ModelModuleBudgetCap = .init()) {
        self.daily = daily; self.monthly = monthly
    }
    var valid: Bool { daily.valid && monthly.valid }
    package var isEmpty: Bool { daily.empty && monthly.empty }
}

/// Reserve the conservative upper bound BEFORE contacting a provider.
/// These values must come from the trusted tokenizer/context and max-output
/// parameter, not a model's estimate of its own usage.
package struct ModelUsageEstimate: Codable, Equatable, Sendable {
    package let inputBound: Int64
    package let outputBound: Int64
    package let price: ModelPrice
    package init(inputBound: Int64, outputBound: Int64, price: ModelPrice) {
        self.inputBound = inputBound; self.outputBound = outputBound; self.price = price
    }
    fileprivate var total: Int64? {
        let (sum, overflow) = inputBound.addingReportingOverflow(outputBound)
        guard !overflow, inputBound >= 0, outputBound > 0 else { return nil }
        return sum
    }
}

/// The provider may omit usage, report only tokens, or report cost separately.
/// Missing fields are unknown, not zero. A trustworthy reported amount may
/// refine accounting but cannot erase a higher estimate of known usage.
package struct ModelUsageActual: Codable, Equatable, Sendable {
    package let inputTokens: Int64?
    package let outputTokens: Int64?
    package let costMicros: Int64?
    package init(inputTokens: Int64? = nil, outputTokens: Int64? = nil, costMicros: Int64? = nil) {
        self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.costMicros = costMicros
    }
    fileprivate var valid: Bool {
        [inputTokens, outputTokens, costMicros].compactMap { $0 }.allSatisfy { $0 >= 0 }
    }
}

package struct ModelBudgetTicket: Codable, Equatable, Sendable {
    package let id: UUID
    fileprivate init(id: UUID = UUID()) { self.id = id }
}

package struct ModelBudgetTotals: Equatable, Sendable {
    package fileprivate(set) var requests: Int64 = 0
    package fileprivate(set) var chargedTokens: Int64 = 0
    package fileprivate(set) var chargedMicros: Int64 = 0
    package fileprivate(set) var knownInputTokens: Int64 = 0
    package fileprivate(set) var knownOutputTokens: Int64 = 0
    package fileprivate(set) var unknownTokenRequests: Int64 = 0
    package fileprivate(set) var unknownCostRequests: Int64 = 0
    package fileprivate(set) var pendingRequests: Int64 = 0
    /// Counter saturation is conservatively considered over budget.
    package fileprivate(set) var saturated = false
}

package enum ModelBudgetError: Error, Equatable, Sendable {
    case invalid
    case exhausted
    case stalePolicy
    case unknownPrice
    case paidWithoutMonetaryCaps
    case invalidTicket
    case alreadyFinished
    case ledgerFull
    case clockMovedBackward
}

/// Value-type, Codable journal for the encrypted local profile. No I/O,
/// provider credentials, text, model output or account identifiers. The host
/// must serialize mutations (e.g. actor or main actor) and persist successfully
/// before dispatch. Pending entries survive restart and consume reservation
/// capacity; never automatically redispatch them after a crash.
package struct ModelBudgetLedger: Codable, Equatable, Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        let ticket: ModelBudgetTicket
        let reservedAt: Date
        let contour: IntelligenceContour
        let module: ModelUsageModule
        let estimate: ModelUsageEstimate
        let reservedMicros: Int64
        var actual: ModelUsageActual?
    }
    private var entries: [Entry] = []
    package init() {}

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func interval(for date: Date, monthly: Bool) -> DateInterval? {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return Self.utc.dateInterval(of: monthly ? .month : .day, for: date)
    }

    /// Requests are attributed to the UTC interval in which they were
    /// reserved, not the interval in which streaming happened to finish.
    package func totals(contour: IntelligenceContour, module: ModelUsageModule? = nil,
                        at: Date, monthly: Bool = false) -> ModelBudgetTotals {
        var result = ModelBudgetTotals()
        guard let interval = interval(for: at, monthly: monthly) else {
            result.saturated = true; return result
        }
        let matching = entries.filter {
            $0.contour == contour && (module == nil || $0.module == module) &&
                $0.reservedAt >= interval.start && $0.reservedAt < interval.end
        }
        for entry in matching {
            func add(_ a: Int64, _ b: Int64) -> Int64 {
                let (sum, overflow) = a.addingReportingOverflow(b)
                if overflow { result.saturated = true; return .max }
                return sum
            }
            result.requests = add(result.requests, 1)
            let actual = entry.actual
            let i = actual?.inputTokens, o = actual?.outputTokens
            if actual == nil { result.pendingRequests = add(result.pendingRequests, 1) }
            if i == nil || o == nil {
                result.unknownTokenRequests = add(result.unknownTokenRequests, 1)
            }
            // Partial usage never earns back an unknown side of the estimate.
            let chargedIn = i ?? entry.estimate.inputBound
            let chargedOut = o ?? entry.estimate.outputBound
            result.knownInputTokens = add(result.knownInputTokens, i ?? 0)
            result.knownOutputTokens = add(result.knownOutputTokens, o ?? 0)
            result.chargedTokens = add(result.chargedTokens, add(chargedIn, chargedOut))
            let derived = entry.estimate.price.ceilingMicros(input: chargedIn, output: chargedOut)
            if actual?.costMicros == nil && entry.estimate.price != .onDevice {
                result.unknownCostRequests = add(result.unknownCostRequests, 1)
            }
            let cost = max(actual?.costMicros ?? 0, derived ?? entry.reservedMicros)
            if derived == nil { result.saturated = true }
            result.chargedMicros = add(result.chargedMicros, cost)
        }
        return result
    }

    private static func permits(_ totals: ModelBudgetTotals, estimate: ModelUsageEstimate,
                                cost: Int64, cap: ModelBudgetCap) -> Bool {
        guard !totals.saturated, let tokens = estimate.total else { return false }
        func fits(_ current: Int64, _ increment: Int64, _ limit: Int64?) -> Bool {
            let (next, overflow) = current.addingReportingOverflow(increment)
            return !overflow && (limit.map { next <= $0 } ?? true)
        }
        return fits(totals.requests, 1, cap.requests) &&
            fits(totals.chargedTokens, tokens, cap.tokens) &&
            fits(totals.chargedMicros, cost, cap.costMicros)
    }

    /// Limits are the owner-approved settings for this contour. The caller
    /// must never select the other contour to bypass its limits or pass an
    /// estimate unbound to the actual model and max output request.
    package mutating func reserve(estimate: ModelUsageEstimate, module: ModelUsageModule,
                                  contour: IntelligenceContour, limits: ModelBudgetLimits,
                                  moduleLimits: ModelModuleBudgetLimits? = nil,
                                  at: Date = Date()) throws -> ModelBudgetTicket {
        guard at.timeIntervalSinceReferenceDate.isFinite, estimate.total != nil,
              limits.daily.valid, limits.monthly.valid,
              moduleLimits?.valid ?? true else { throw ModelBudgetError.invalid }
        guard let cost = estimate.price.ceilingMicros(input: estimate.inputBound,
                                                       output: estimate.outputBound)
        else { throw ModelBudgetError.unknownPrice }
        if !estimate.price.isKnownFree &&
            (limits.daily.costMicros == nil || limits.monthly.costMicros == nil) {
            throw ModelBudgetError.paidWithoutMonetaryCaps
        }
        guard entries.count < 100_000 else { throw ModelBudgetError.ledgerFull }
        if let latest = entries.last?.reservedAt, at < latest {
            throw ModelBudgetError.clockMovedBackward
        }
        guard Self.permits(totals(contour: contour, at: at), estimate: estimate, cost: cost, cap: limits.daily),
              Self.permits(totals(contour: contour, at: at, monthly: true),
                           estimate: estimate, cost: cost, cap: limits.monthly)
        else { throw ModelBudgetError.exhausted }
        // Both limits consume the very same reservation, not two ledger
        // entries. Check the trusted current module totals before appending.
        if let moduleLimits {
            guard Self.permits(totals(contour: contour, module: module, at: at),
                               estimate: estimate, cost: cost, cap: moduleLimits.daily.asBudgetCap),
                  Self.permits(totals(contour: contour, module: module, at: at, monthly: true),
                               estimate: estimate, cost: cost, cap: moduleLimits.monthly.asBudgetCap)
            else { throw ModelBudgetError.exhausted }
        }
        let ticket = ModelBudgetTicket()
        entries.append(.init(ticket: ticket, reservedAt: at, contour: contour, module: module,
                             estimate: estimate, reservedMicros: cost, actual: nil))
        return ticket
    }

    /// Settle exactly once. If a failed request's usage is uncertain, pass an
    /// empty ModelUsageActual; the reservation is charged and remains visible
    /// as unknown. Do not retry merely to get a usage report.
    package mutating func finish(ticket: ModelBudgetTicket, usage: ModelUsageActual) throws {
        guard usage.valid else { throw ModelBudgetError.invalid }
        guard let index = entries.firstIndex(where: { $0.ticket == ticket })
        else { throw ModelBudgetError.invalidTicket }
        guard entries[index].actual == nil else { throw ModelBudgetError.alreadyFinished }
        entries[index].actual = usage
    }

    // The enforcing OpenRouter profile state never persists a paid estimate
    // or a module assigned to the wrong contour. General ledger educational
    // tests may still exercise explicit paid pricing in standalone instances.
    var validFreeProfile: Bool {
        entries.allSatisfy {
            $0.estimate.price == .free &&
                ($0.contour == .engineering) == ($0.module == .engineering)
        }
    }
    var hasPositiveReportedCost: Bool {
        entries.contains { ($0.actual?.costMicros ?? 0) > 0 }
    }
    func hasUsableCapacity(at: Date) -> Bool {
        at.timeIntervalSinceReferenceDate.isFinite && entries.count < 100_000 &&
            (entries.last.map { at >= $0.reservedAt } ?? true)
    }

    private enum CodingKeys: String, CodingKey { case entries }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decode([Entry].self, forKey: .entries)
        guard decoded.count <= 100_000,
              Set(decoded.map(\.ticket.id)).count == decoded.count,
              zip(decoded, decoded.dropFirst()).allSatisfy({ pair in pair.0.reservedAt <= pair.1.reservedAt }),
              decoded.allSatisfy({ row in
                  row.reservedAt.timeIntervalSinceReferenceDate.isFinite &&
                  row.estimate.total != nil && (row.actual?.valid ?? true) &&
                  row.estimate.price.ceilingMicros(input: row.estimate.inputBound,
                                                   output: row.estimate.outputBound) == row.reservedMicros
              }) else { throw ModelBudgetError.invalid }
        entries = decoded
    }
}
