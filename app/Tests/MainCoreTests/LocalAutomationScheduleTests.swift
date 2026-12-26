import Foundation
import MainDomain
import Testing
@testable import MainCore

struct LocalAutomationScheduleTests {
    private func date(_ raw: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: raw)) }

    @Test func defaultDisabledAndEnableDoesNotBackfillPastSlot() throws {
        let start = try date("2026-12-26T10:00:00Z") // 13:00 Moscow
        var state = LocalAutomationSchedule()
        #expect(state.rules.count == 4 && state.rules.allSatisfy { !$0.settings.enabled })
        #expect(state.due(now: start).isEmpty)
        try state.configure(.dailyBrief, .init(enabled: true, minute: 8 * 60), now: start)
        #expect(state.due(now: start).isEmpty)
        let next = try #require(state.rules.first { $0.kind == .dailyBrief }?.next(now: start))
        #expect(next == (try date("2026-12-27T05:00:00Z")))
    }

    @Test func sameDayWakePersistsOneSlotAndNeverReplaysPreviousDay() throws {
        var state = LocalAutomationSchedule()
        let enabled = try date("2026-12-26T03:00:00Z")
        let slot = try date("2026-12-26T05:00:00Z"), wake = try date("2026-12-26T09:30:00Z")
        try state.configure(.dailyBrief, .init(enabled: true, minute: 8 * 60), now: enabled)
        #expect(state.due(now: enabled).isEmpty)
        let due = state.due(now: wake)
        #expect(due.count == 1 && due.first?.0 == .dailyBrief && due.first?.1 == slot)
        try state.record(.dailyBrief, result: .complete("Синтетическая сводка", grants: .init()), slot: slot, now: wake)
        #expect(state.due(now: wake).isEmpty)
        let persisted = try JSONEncoder().encode(state)
        let reopened = try JSONDecoder().decode(LocalAutomationSchedule.self, from: persisted)
        #expect(reopened == state && reopened.due(now: wake).isEmpty)
        let late = try date("2026-12-30T12:00:00Z")
        let onlyToday = reopened.due(now: late)
        #expect(onlyToday.count == 1 && onlyToday.first?.0 == .dailyBrief)
        #expect(onlyToday.first?.1 == (try date("2026-12-30T05:00:00Z")))
        #expect(reopened.due(now: enabled).isEmpty)
    }

    @Test func weekdayAndWeeklySchedulesRespectMoscowCalendar() throws {
        var state = LocalAutomationSchedule()
        let before = try date("2026-12-25T00:00:00Z")
        let saturday = try date("2026-12-26T12:00:00Z"), monday = try date("2026-12-28T12:00:00Z")
        try state.configure(.deadlines, .init(enabled: true, minute: 9 * 60, cadence: .weekdays), now: before)
        try state.configure(.goals, .init(enabled: true, minute: 18 * 60, cadence: .weekly, weekday: 2), now: before)
        #expect(state.due(now: saturday).isEmpty)
        #expect(state.due(now: monday).map(\.0) == [.deadlines])
        let evening = try date("2026-12-28T16:00:00Z")
        #expect(state.due(now: evening).map(\.0) == [.deadlines, .goals])
        #expect(state.due(now: evening).last?.1 == (try date("2026-12-28T15:00:00Z")))
    }

    @Test func editDisableAndClockRollbackDoNotReexecuteOldSlot() throws {
        var state = LocalAutomationSchedule()
        let before = try date("2026-12-26T03:00:00Z"), later = try date("2026-12-26T09:00:00Z")
        let oldSlot = try date("2026-12-26T05:00:00Z")
        try state.configure(.dailyBrief, .init(enabled: true, minute: 8 * 60), now: before)
        try state.record(.dailyBrief, result: .unavailable, slot: oldSlot, now: later)
        // Moving the clock backwards or changing to an earlier time cannot
        // replay a committed slot. Re-enabling starts from now.
        try state.configure(.dailyBrief, .init(enabled: true, minute: 7 * 60), now: later)
        #expect(state.due(now: later).isEmpty)
        try state.configure(.dailyBrief, .init(enabled: false, minute: 7 * 60), now: later)
        #expect(state.due(now: try date("2026-12-29T12:00:00Z")).isEmpty)
        try state.configure(.dailyBrief, .init(enabled: true, minute: 7 * 60), now: later)
        #expect(state.due(now: before).isEmpty && state.due(now: later).isEmpty)
        #expect(throws: DomainError.invalid) {
            try state.configure(.dailyBrief, .init(enabled: true, minute: 1440), now: later)
        }
    }

    @Test func civilTimeGapAndRepeatedTimeAreDeterministic() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        var gap = LocalAutomationSchedule()
        try gap.configure(.dailyBrief, .init(enabled: true, minute: 2 * 60 + 30),
                          now: date("2027-03-13T00:00:00Z"))
        #expect(gap.due(now: try date("2027-03-14T18:00:00Z"), calendar: calendar).isEmpty)
        var repeatSlot = LocalAutomationSchedule()
        try repeatSlot.configure(.dailyBrief, .init(enabled: true, minute: 90), now: date("2026-10-31T00:00:00Z"))
        let now = try date("2026-11-01T07:00:00Z")
        let slot = try #require(repeatSlot.due(now: now, calendar: calendar).first?.1)
        #expect(slot == (try date("2026-11-01T05:30:00Z")))
        try repeatSlot.record(.dailyBrief, result: .unavailable, slot: slot, now: now, calendar: calendar)
        #expect(repeatSlot.due(now: now, calendar: calendar).isEmpty)
    }

    @Test func invalidSchemaAndDuplicatePresetCannotActivate() throws {
        let pristine = LocalAutomationSchedule()
        let data = try JSONEncoder().encode(pristine)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rules = try #require(json["rules"] as? [[String: Any]])
        rules[1] = rules[0]; json["rules"] = rules
        let duplicate = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: DomainError.damaged) { try JSONDecoder().decode(LocalAutomationSchedule.self, from: duplicate) }
        json["version"] = 2
        let unknown = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: DomainError.damaged) { try JSONDecoder().decode(LocalAutomationSchedule.self, from: unknown) }
    }
}
