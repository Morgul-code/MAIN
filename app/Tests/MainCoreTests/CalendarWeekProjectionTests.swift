import Foundation
import Testing
@testable import MainCore

struct CalendarWeekProjectionTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    private func event(_ title: String, _ start: Date, _ end: Date, allDay: Bool = false) -> CalendarReadRow {
        .init(title: title, start: start, end: end, allDay: allDay, calendarLabel: "Synthetic calendar")
    }

    @Test func projectsEightDayGridAcrossDSTAndRetainsEmptyDays() throws {
        let window = try #require(CalendarReadWindow(now: date(2026, 3, 5, 17), calendar: calendar))
        let page = CalendarReadPage.preview([], in: window)
        let days = CalendarWeekProjection.days(page)
        #expect(days.count == 8)
        #expect(days.first?.start == date(2026, 3, 5))
        #expect(days.last?.start == date(2026, 3, 12) && days.last?.end == date(2026, 3, 13))
        #expect(days.allSatisfy { $0.events.isEmpty })
        #expect(days[3].end.timeIntervalSince(days[3].start) == 23 * 3600)
        #expect(days.dropLast().enumerated().allSatisfy { index, day in day.end == days[index + 1].start })
    }

    @Test func excludesExclusiveMidnightAndKeepsOriginalMultiDayIdentity() throws {
        let window = try #require(CalendarReadWindow(now: date(2026, 3, 5), calendar: calendar))
        let holiday = event("All day", date(2026, 3, 4), date(2026, 3, 7), allDay: true)
        let overnight = event("Overnight", date(2026, 3, 5, 23), date(2026, 3, 6, 2))
        let exactMidnight = event("Ends at midnight", date(2026, 3, 6, 22), date(2026, 3, 7))
        let zero = event("At midnight", date(2026, 3, 7), date(2026, 3, 7))
        let page = CalendarReadPage.preview([overnight, holiday, exactMidnight, zero], in: window)
        let days = CalendarWeekProjection.days(page)
        #expect(days[0].events.map(\.id) == [holiday.id, overnight.id])
        #expect(days[1].events.map(\.id) == [holiday.id, overnight.id, exactMidnight.id])
        #expect(days[2].events.map(\.id) == [zero.id])
        #expect(days[0].events[0].continuesBefore && days[0].events[0].continuesAfter)
        #expect(days[1].events[0].continuesBefore && !days[1].events[0].continuesAfter)
        let first = days[0].events[1], second = days[1].events[1]
        #expect(first.id == second.id && first.row == second.row && first.row.start == overnight.start && second.row.end == overnight.end)
        #expect(first.visibleEnd == date(2026, 3, 6) && second.visibleStart == date(2026, 3, 6))
        #expect(!first.continuesBefore && first.continuesAfter && second.continuesBefore && !second.continuesAfter)
    }

    @Test func clipsFirstAndLastDayWithoutCreatingDuplicateOriginalRows() throws {
        let window = try #require(CalendarReadWindow(now: date(2026, 3, 5, 12), calendar: calendar))
        let span = event("Long meeting", date(2026, 3, 1, 23), date(2026, 3, 14, 3))
        let page = CalendarReadPage.preview([span], in: window)
        let days = CalendarWeekProjection.days(page)
        #expect(page.rows.count == 1 && days.count == 8)
        #expect(days.allSatisfy { $0.events.count == 1 && $0.events.first?.id == span.id })
        #expect(days.first?.events.first?.visibleStart == window.start && days.last?.events.first?.visibleEnd == window.end)
        #expect(days.allSatisfy { $0.events.first?.continuesBefore == true && $0.events.first?.continuesAfter == true })
    }

    @Test func colorSlotsStayStableAndBounded() {
        let sources = (0..<100).map { "Synthetic account \($0)" }
        let slots = sources.map { CalendarWeekProjection.colorSlot(source: $0) }
        #expect(slots.allSatisfy { (0..<7).contains($0) })
        #expect(Set(slots).count == 7)
        #expect(slots == sources.map { CalendarWeekProjection.colorSlot(source: $0) })
        #expect(CalendarWeekProjection.colorSlot(source: nil) == 0)
    }
}
