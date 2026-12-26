import Foundation
import Testing
@testable import MainCore

struct CalendarReadTests {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return result
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func inclusiveEightLocalDaysAcrossDST() throws {
        let window = try #require(CalendarReadWindow(now: day(2026, 3, 5, 14), calendar: calendar))
        #expect(window.start == day(2026, 3, 5))
        #expect(window.end == day(2026, 3, 13))
        #expect(window.end.timeIntervalSince(window.start) == 191 * 3600)
        #expect(window.includes(start: window.start, end: window.start))
        #expect(!window.includes(start: window.end, end: window.end))
        #expect(!window.includes(start: day(2026, 3, 4), end: window.start))
        #expect(window.includes(start: day(2026, 3, 4), end: day(2026, 3, 6)))
        #expect(window.includes(start: day(2026, 3, 12), end: day(2026, 3, 15)))
        #expect(!window.includes(start: window.end, end: window.start))
        #expect(!window.includes(start: Date(timeIntervalSinceReferenceDate: .infinity), end: window.end))
    }

    @Test func onlyOverlappingEventsSortedAndTitlesBounded() throws {
        let window = try #require(CalendarReadWindow(now: day(2026, 3, 5, 12), calendar: calendar))
        let early = CalendarReadRow(title: nil, start: day(2026, 3, 4), end: day(2026, 3, 6), allDay: true)
        let late = CalendarReadRow(title: "  \(String(repeating: "A", count: 310))  ", start: day(2026, 3, 12), end: day(2026, 3, 12, 14), allDay: false)
        let other = CalendarReadRow(title: "Outside", start: day(2026, 3, 13), end: day(2026, 3, 14), allDay: true)
        let page = CalendarReadPage.preview([late, other, early], in: window)
        #expect(page.rows.map(\.id) == [early.id, late.id])
        #expect(page.rows.first?.title == "Без названия")
        #expect(page.rows.last?.title.count == 300)
        #expect(page.additional == 0)
    }

    @Test func explicitlyReportsUnshownEvents() throws {
        let window = try #require(CalendarReadWindow(now: day(2026, 3, 5), calendar: calendar))
        let rows = (0..<205).map { index in
            CalendarReadRow(title: "Fixture \(index)", start: window.start.addingTimeInterval(Double(index)), end: window.end, allDay: false)
        }
        let page = CalendarReadPage.preview(rows.reversed(), in: window)
        #expect(page.rows.count == 200)
        #expect(page.additional == 5)
        #expect(page.rows.first?.id == rows.first?.id)
        #expect(page.rows.last?.id == rows[199].id)
    }
}
