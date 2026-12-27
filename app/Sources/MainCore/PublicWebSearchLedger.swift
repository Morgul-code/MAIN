import Foundation

/// Local guard, not a claim about either provider's account/IP quota or billing.
/// Every attempted dispatch is charged to MAIN's rolling count, even if a
/// cancellation, timeout, malformed reply, or crash leaves usage unknown.
package struct PublicWebSearchUsage: Equatable, Sendable {
    package let attempts24h, attempts30d, unknown30d, reportedCredits30d: Int
    package let reportedExaMicroDollars30d: Int
    package let tavilyAttempts30d, exaAttempts30d: Int
    package let nextAllowed: Date?
    package let billingBlocked: Bool
    package static let dailyLimit = 10
    package static let monthlyLimit = 120
}

struct PublicWebSearchLedger: Codable, Equatable, Sendable {
    struct Attempt: Codable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let mode: PublicWebSearchMode
        var settled = false
        var credits: Int?
        var microDollars: Int?
    }
    private(set) var attempts: [Attempt] = []
    private(set) var last: Date?
    private(set) var blockedUntil: Date?
    private(set) var billingBlocked = false

    private static let day: TimeInterval = 86_400
    private static let month: TimeInterval = 30 * day
    private static func validDate(_ date: Date) -> Bool {
        (0...7_258_118_400).contains(date.timeIntervalSince1970)
    }
    func validate() throws {
        guard attempts.count <= PublicWebSearchUsage.monthlyLimit,
              Set(attempts.map(\.id)).count == attempts.count,
              attempts.allSatisfy({ Self.validDate($0.date) &&
                  ($0.credits.map { (0...1).contains($0) } ?? true) &&
                  ($0.microDollars.map { (0...4000).contains($0) } ?? true) &&
                  ($0.mode.service == .tavily ? $0.microDollars == nil : $0.credits == nil) &&
                  (($0.credits == nil && $0.microDollars == nil) || $0.settled) }),
              last.map(Self.validDate) ?? attempts.isEmpty,
              blockedUntil.map(Self.validDate) ?? true,
              attempts.allSatisfy({ item in last.map { item.date <= $0 } ?? false }),
              zip(attempts, attempts.dropFirst()).allSatisfy({ $0.0.date <= $0.1.date })
        else { throw PublicWebSearchIssue.malformed }
    }

    func snapshot(now: Date) throws -> PublicWebSearchUsage {
        try validate()
        guard Self.validDate(now), last.map({ now >= $0 }) ?? true else { throw PublicWebSearchIssue.clock }
        let month = attempts.filter { now.timeIntervalSince($0.date) < Self.month }
        let day = month.filter { now.timeIntervalSince($0.date) < Self.day }
        var next = blockedUntil.flatMap { $0 > now ? $0 : nil }
        if let latest = last, now.timeIntervalSince(latest) < 5 { next = max(next ?? now, latest.addingTimeInterval(5)) }
        if day.count >= PublicWebSearchUsage.dailyLimit, let oldest = day.first {
            next = max(next ?? now, oldest.date.addingTimeInterval(Self.day))
        }
        if month.count >= PublicWebSearchUsage.monthlyLimit, let oldest = month.first {
            next = max(next ?? now, oldest.date.addingTimeInterval(Self.month))
        }
        return .init(attempts24h: day.count, attempts30d: month.count,
                     unknown30d: month.filter { $0.credits == nil && $0.microDollars == nil }.count,
                     reportedCredits30d: month.compactMap(\.credits).reduce(0,+),
                     reportedExaMicroDollars30d: month.compactMap(\.microDollars).reduce(0,+),
                     tavilyAttempts30d: month.filter { $0.mode.service == .tavily }.count,
                     exaAttempts30d: month.filter { $0.mode.service == .exa }.count,
                     nextAllowed: next, billingBlocked: billingBlocked)
    }

    mutating func reserve(id: UUID, mode: PublicWebSearchMode, now: Date) throws {
        let current = try snapshot(now: now)
        guard !billingBlocked else { throw PublicWebSearchIssue.billingBlocked }
        guard current.nextAllowed == nil, !attempts.contains(where: { $0.id == id })
        else { throw PublicWebSearchIssue.quota }
        attempts.removeAll { now.timeIntervalSince($0.date) >= Self.month }
        attempts.append(.init(id: id, date: now, mode: mode))
        last = now
        try validate()
    }

    mutating func settle(id: UUID, credits: Int?, microDollars: Int? = nil, issue: PublicWebSearchIssue?, now: Date) throws {
        try validate()
        guard Self.validDate(now), let index = attempts.firstIndex(where: { $0.id == id }),
              !attempts[index].settled, credits.map({ (0...1).contains($0) }) ?? true,
              microDollars.map({ (0...4000).contains($0) }) ?? true,
              (attempts[index].mode.service == .tavily ? microDollars == nil : credits == nil)
        else { throw PublicWebSearchIssue.stale }
        attempts[index].settled = true
        attempts[index].credits = credits
        attempts[index].microDollars = microDollars
        if issue == .billingBlocked { billingBlocked = true }
        if case .some(.limited(let delay)) = issue {
            // At least 60 seconds; no retry is scheduled.
            let until = max(now, last ?? now).addingTimeInterval(Double(max(60, delay ?? 60)))
            blockedUntil = max(blockedUntil ?? until, until)
        }
        try validate()
    }
}
