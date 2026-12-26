import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct CalendarLocalCopyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ title: String, key: Character, offset: TimeInterval, length: TimeInterval = 3600, allDay: Bool = false) -> CalendarReadRow {
        let start = now.addingTimeInterval(offset)
        return .init(title: title, start: start, end: start.addingTimeInterval(length), allDay: allDay,
                     fingerprint: String(repeating: key, count: 64))
    }

    @Test func calendarSelectionIsPersistentAndProfileLocal() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        #expect(ws.calendarSelection == nil)
        try ws.setCalendarSelection(["calendar-B", "calendar-A"])
        #expect(ws.calendarSelection == ["calendar-A", "calendar-B"])
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.calendarSelection == ["calendar-A", "calendar-B"])
        #expect(try lab.workspace(lab.server(), client: "other-profile").calendarSelection == nil)
        #expect(throws: DomainError.invalid) { try reopened.setCalendarSelection(["same", "same"]) }
        try reopened.setCalendarSelection(nil)
        #expect(try lab.workspace(lab.server()).calendarSelection == nil)
    }

    @Test func explicitCopyKeepsFixedLocalBookingAndDeduplicatesOnReopen() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let event = row("Synthetic meeting", key: "a", offset: 3600)
        #expect(throws: DomainError.forbidden) { try ws.copyCalendarEvents([event], now: now) }
        try ws.setCalendarSelection(["calendar-A"])
        let result = try ws.copyCalendarEvents([event], now: now)
        #expect(result.saved == 1)
        let record = try #require(ws.records.first)
        #expect(record.current?.sensitivity == .device && record.current?.localContext == false && record.current?.audience == nil)
        #expect(record.current?.booking?.type == .fixed && record.current?.booking?.start == event.start && record.current?.booking?.minutes == 60)
        #expect(ws.queue.isEmpty && ws.cursor == 0)
        let reopened = try lab.workspace(lab.server())
        let refreshed = row("Updated title on same source", key: "a", offset: 7200)
        #expect(try reopened.copyCalendarEvents([refreshed], now: now).duplicates == 1)
        #expect(reopened.records.count == 1 && reopened.records.first?.current?.text == "Synthetic meeting")
    }

    @Test func reportsIntervalsAndSkipsUnsupportedRatherThanReplacing() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        try ws.setCalendarSelection(["calendar-A"])
        let first = row("Synthetic A", key: "a", offset: 3600)
        let overlap = row("Synthetic conflict", key: "b", offset: 3700)
        let allDay = row("All day", key: "c", offset: 86400, length: 86400, allDay: true)
        let after = row("Synthetic A", key: "d", offset: 14_400)
        let result = try ws.copyCalendarEvents([first, overlap, allDay, after], now: now)
        #expect(result.saved == 2 && result.conflicts == 1 && result.unsupported == 1)
        #expect(ws.records.count == 2 && ws.queue.isEmpty)
    }
}
