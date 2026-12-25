import Foundation
import MainDomain
import Testing
@testable import MainCore

struct DotPlannerOracleTests {
    private struct Generator {
        var state: UInt64 = 0x4D41494E
        mutating func next(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 32) % UInt64(count))
        }
    }

    @Test func earliestWindowAgreesWithMinuteOracle() throws {
        let f = Examples()
        var rng = Generator()
        for index in 0..<250 {
            var rules = DayRules()
            rules.from = 7 * 60 + rng.next(240)
            rules.until = 16 * 60 + rng.next(420)
            rules.buffer = rng.next(91)
            let minutes = 5 + rng.next(180), travel = rng.next(91)
            let now = f.at(0, 360 + rng.next(700))
            let due = f.at(0, 600 + rng.next(840))
            var proposed = Booking(minutes)
            proposed.travel = travel
            if index % 3 == 0 { proposed.earliest = f.at(0, 540 + rng.next(480)) }
            var busy: [Booking] = []
            for _ in 0..<5 {
                var other = Booking(5 + rng.next(180), start: f.at(0, 300 + rng.next(1050)), type: .fixed)
                other.travel = rng.next(121)
                busy.append(other)
            }
            // Independent enumeration of all allowed five-minute starts. Each
            // interval includes both travel margins and the required break.
            let expected = stride(from: 0, to: 1440, by: 5).first { minute in
                let at = f.at(0, minute), end = f.at(0, minute + minutes)
                if minute - travel < rules.from || minute + minutes + travel > rules.until { return false }
                if at < now.addingTimeInterval(Double(travel * 60)) || end > due { return false }
                if let earliest = proposed.earliest, at < earliest { return false }
                return busy.allSatisfy { other in
                    guard let left = other.start, let right = other.end else { return true }
                    let gap = Double((travel + other.travel + rules.buffer) * 60)
                    return end.addingTimeInterval(gap) <= left || right.addingTimeInterval(gap) <= at
                }
            }.map { f.at(0, $0) }
            let actual = Planner.place(proposed, due: due, day: f.day, now: now, rules: rules, busy: busy)
            #expect(actual?.start == expected, "Scenario \(index)")
            if let actual {
                #expect(Schedule.fits(actual, due: due, rules: rules))
                #expect(busy.allSatisfy { !Schedule.overlaps(actual, $0, gap: rules.buffer) })
            }
        }
    }
}
