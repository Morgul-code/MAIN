import Foundation
import MainDomain
import Testing
@testable import MainCore

struct CalendarDraftTests {
    @Test func mappedBookingIsFixedDeviceOnlyAndHasNoModelContext() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let start = now.addingTimeInterval(3600)
        let key = String(repeating: "a", count: 64)
        let row = CalendarReadRow(title: "  Synthetic\tmeeting\nroom  ", start: start,
                                  end: start.addingTimeInterval(3600), allDay: false,
                                  calendarLabel: "Synthetic calendar", fingerprint: key)
        let draft = try row.localDraft(now: now)
        #expect(draft.text == "Synthetic meeting room")
        #expect(draft.source == "Календарь macOS · " + key)
        #expect(draft.kind == .task && draft.category == .routine && draft.sensitivity == .device)
        #expect(!draft.localContext && draft.audience == nil)
        #expect(draft.booking == Booking(60, start: start, type: .fixed))
        try draft.validate()
        let sameEvent = CalendarReadRow(title: "Updated title", start: start.addingTimeInterval(60),
                                        end: start.addingTimeInterval(3660), allDay: false, fingerprint: key)
        #expect(try sameEvent.localDraft(now: now).source == draft.source)
    }
}
