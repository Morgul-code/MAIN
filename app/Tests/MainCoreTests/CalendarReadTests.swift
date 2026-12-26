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

    @Test func oneDayWindowIncludesOnlyTodayAcrossDaylightSavings() throws {
        let window = try #require(CalendarReadWindow(now: day(2026, 3, 8, 12), calendar: calendar, days: 1))
        #expect(window.start == day(2026, 3, 8))
        #expect(window.end == day(2026, 3, 9))
        #expect(window.end.timeIntervalSince(window.start) == 23 * 3600)
        #expect(window.includes(start: day(2026, 3, 7, 23), end: day(2026, 3, 8, 1)))
        #expect(!window.includes(start: window.end, end: day(2026, 3, 9, 1)))
        #expect(CalendarReadWindow(now: window.start, calendar: calendar, days: 0) == nil)
        #expect(CalendarReadWindow(now: window.start, calendar: calendar, days: 9) == nil)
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

extension CalendarReadTests {
    @Test func copyDoesNotRoundUnsupportedEventsAndRequiresStableDigest() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = now.addingTimeInterval(3600)
        let key = String(repeating: "a", count: 64)
        func row(seconds: Double = 3600, allDay: Bool = false, fingerprint: String? = key) -> CalendarReadRow {
            .init(title: "Fixture", start: start, end: start.addingTimeInterval(seconds), allDay: allDay, fingerprint: fingerprint)
        }
        #expect(row().copyMinutes(now: now) == 60)
        #expect(row(seconds: 299).copyMinutes(now: now) == nil)
        #expect(row(seconds: 3601).copyMinutes(now: now) == nil)
        #expect(row(seconds: 43201).copyMinutes(now: now) == nil)
        #expect(row(allDay: true).copyMinutes(now: now) == nil)
        #expect(row(fingerprint: nil).copyMinutes(now: now) == nil)
        #expect(row(fingerprint: String(repeating: "z", count: 64)).copyMinutes(now: now) == nil)
        #expect(row().copyMinutes(now: start.addingTimeInterval(1)) == nil)
    }

    @Test func newEventRequiresFutureTimeAndNamedCalendar() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = now.addingTimeInterval(1800), end = start.addingTimeInterval(3600)
        #expect(CalendarCreateDraft(calendarID: "test", title: " Synthetic meeting ", start: start, end: end, now: now)?.title == "Synthetic meeting")
        #expect(CalendarCreateDraft(calendarID: "", title: "Synthetic meeting", start: start, end: end, now: now) == nil)
        #expect(CalendarCreateDraft(calendarID: "test", title: "\n", start: start, end: end, now: now) == nil)
        #expect(CalendarCreateDraft(calendarID: "test", title: "Meeting", start: start, end: now, now: now) == nil)
        #expect(CalendarCreateDraft(calendarID: "test", title: "Meeting", start: now.addingTimeInterval(-1), end: end, now: now) == nil)
    }
}
