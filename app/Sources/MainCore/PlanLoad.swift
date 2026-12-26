import Foundation
import MainDomain

package struct PlanLoad: Identifiable, Equatable, Sendable {
    package struct Block: Sendable {
        package let booking: Booking
        package let proposed: Bool
        package init(_ booking: Booking, proposed: Bool) {
            self.booking = booking; self.proposed = proposed
        }
    }
    package let date: Date
    package let windowMinutes: Int
    package let savedMinutes: Int
    package let proposedAdditionalMinutes: Int
    package var id: Date { date }
    package var coveredMinutes: Int { savedMinutes + proposedAdditionalMinutes }
    package var uncoveredMinutes: Int { windowMinutes - coveredMinutes }

    /// Coverage of visible agenda blocks, not proof of actual availability.
    /// Include travel both ways and one trailing spacing buffer; merge
    /// overlapping intervals and clamp to each planning window.
    package static func preview(_ blocks: [Block], date: Date, days: Int,
                                rules: DayRules) -> [PlanLoad] {
        guard (0..<1440).contains(rules.from), (1...1440).contains(rules.until),
              rules.from < rules.until, (0...90).contains(rules.buffer) else { return [] }
        struct Interval {
            let from, to: Int
        }
        func union(_ intervals: [Interval]) -> Int {
            let sorted = intervals.sorted { $0.from == $1.from ? $0.to < $1.to : $0.from < $1.from }
            var end = 0, count = 0
            for interval in sorted {
                count += max(0, interval.to - max(interval.from, end))
                end = max(end, interval.to)
            }
            return count
        }
        return (0..<max(1, min(7, days))).map { offset in
            let day = Schedule.day(date, plus: offset)
            let window = rules.until - rules.from
            let start = day.addingTimeInterval(Double(rules.from) * 60)
            var saved: [Interval] = [], all: [Interval] = []
            for block in blocks {
                let b = block.booking
                guard let at = b.start, let end = b.end,
                      (5...720).contains(b.minutes), (0...180).contains(b.travel), (0...180).contains(b.travelBack) else { continue }
                let a = at.addingTimeInterval(-Double(b.travel) * 60).timeIntervalSince(start) / 60
                let z = end.addingTimeInterval(Double(b.travelBack + rules.buffer) * 60).timeIntervalSince(start) / 60
                guard a.isFinite, z.isFinite, a < Double(window), z > 0 else { continue }
                let interval = Interval(from: Int(max(0, floor(a))), to: Int(min(Double(window), ceil(z))))
                guard interval.from < interval.to else { continue }
                all.append(interval)
                if !block.proposed { saved.append(interval) }
            }
            let committed = union(saved)
            return .init(date: day, windowMinutes: window, savedMinutes: committed,
                         proposedAdditionalMinutes: union(all) - committed)
        }
    }
}
