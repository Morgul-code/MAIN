import Foundation
import MainDomain
import Testing
@testable import MainCore

struct PlanLoadTests {
    private let day = Schedule.day(Date(timeIntervalSince1970: 1_800_000_000))
    private func at(_ minute: Int) -> Date { day.addingTimeInterval(Double(minute)*60) }
    private func block(_ minute: Int, _ duration: Int, travel: Int = 0, proposed: Bool = false) -> PlanLoad.Block {
        var b = Booking(duration, start: at(minute))
        b.travel = travel
        return .init(b, proposed: proposed)
    }
    @Test func travelBuffersClippingAndNoDoubleCounting() {
        var r = DayRules(); r.from = 600; r.until = 720; r.buffer = 10
        let loads = PlanLoad.preview([block(590, 30, travel: 5), block(615, 30, travel: 5),
                                      block(640, 45, proposed: true), block(700, 60, proposed: true)],
                                     date: day, days: 1, rules: r)
        // Saved coverage [600,660); combined [600,695) + [700,720).
        #expect(loads.first?.savedMinutes == 60)
        #expect(loads.first?.proposedAdditionalMinutes == 55)
        #expect(loads.first?.uncoveredMinutes == 5)
    }
    @Test func crossMidnightAndEmptyWindow() {
        var r = DayRules(); r.from = 0; r.until = 1440; r.buffer = 10
        let loads = PlanLoad.preview([block(1435, 20, travel: 10)], date: day, days: 3, rules: r)
        #expect(loads.map(\.savedMinutes) == [15,35,0])
        #expect(loads.allSatisfy { $0.coveredMinutes + $0.uncoveredMinutes == $0.windowMinutes })
        r.until = 0
        #expect(PlanLoad.preview([], date: day, days: 7, rules: r).isEmpty)
    }
    @Test func independentMinuteGridOracle() {
        var r = DayRules(); r.from = 540; r.until = 1020; r.buffer = 15
        for offset in 0..<25 {
            let blocks = (0..<12).map { i in
                block(480 + (i*37 + offset*23)%620, 5+(i*11)%90,
                      travel: (i*7)%45, proposed: i%3 == 0)
            }
            func marked(_ minute: Int, savedOnly: Bool) -> Bool {
                blocks.contains { b in
                    guard !savedOnly || !b.proposed, let a = b.booking.start, let z = b.booking.end else { return false }
                    return at(minute) >= a.addingTimeInterval(-Double(b.booking.travel)*60) &&
                        at(minute) < z.addingTimeInterval(Double(b.booking.travel+r.buffer)*60)
                }
            }
            let committed = (r.from..<r.until).filter { marked($0,savedOnly:true) }.count
            let total = (r.from..<r.until).filter { marked($0,savedOnly:false) }.count
            let actual = PlanLoad.preview(blocks, date: day, days: 1, rules: r).first
            #expect(actual?.savedMinutes == committed && actual?.coveredMinutes == total)
        }
    }
}
