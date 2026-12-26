import Foundation

/// Local and ephemeral calendar display. The interval ends at the beginning
/// of the eighth day (today and the following seven calendar days), not after
/// a fixed number of seconds: daylight-saving changes must not change its days.
package struct CalendarReadWindow: Equatable, Sendable {
    package let start: Date
    package let end: Date
    package let calendar: Calendar

    package init?(now: Date, calendar: Calendar = .current, days: Int = 8) {
        guard now.timeIntervalSinceReferenceDate.isFinite, (1...8).contains(days) else { return nil }
        let start = calendar.startOfDay(for: now)
        guard let eighth = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        let end = calendar.startOfDay(for: eighth)
        guard end > start else { return nil }
        self.start = start; self.end = end; self.calendar = calendar
    }

    package func includes(start: Date, end: Date) -> Bool {
        guard start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
              start <= end else { return false }
        if start == end { return self.start <= start && start < self.end }
        return start < self.end && self.start < end
    }
}

/// These fields are the entire read-only projection of an EventKit event.
/// The only identifier is an optional digest for one-time copying. No raw event
/// identifiers, notes, URLs, locations or attendees.
package struct CalendarReadRow: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let title: String
    package let start: Date
    package let end: Date
    package let allDay: Bool
    package let calendarLabel: String?
    package let fingerprint: String?

    package init(title: String?, start: Date, end: Date, allDay: Bool,
                 calendarLabel: String? = nil, fingerprint: String? = nil) {
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = cleaned.isEmpty ? "Без названия" : String(cleaned.prefix(300))
        self.start = start; self.end = end; self.allDay = allDay
        self.calendarLabel = calendarLabel; self.fingerprint = fingerprint
    }

    /// MAIN scheduling can represent only blocks of 5–720 minutes.
    /// Reject ambiguous/all-day/non-minute boundaries rather than silently round.
    package func copyMinutes(now: Date) -> Int? {
        guard !allDay, let key = fingerprint, key.count == 64,
              key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              now.timeIntervalSinceReferenceDate.isFinite, start >= now, end > start else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard (300...43200).contains(seconds), seconds.truncatingRemainder(dividingBy: 60) == 0 else { return nil }
        return Int(seconds / 60)
    }
}

/// Reviewable manual write draft, without attendees, reminders or repeat rules.
package struct CalendarCreateDraft: Equatable, Sendable {
    package let calendarID: String
    package let title: String
    package let start: Date
    package let end: Date

    package init?(calendarID: String, title: String, start: Date, end: Date, now: Date) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !calendarID.isEmpty, calendarID.utf8.count <= 4096,
              !cleaned.isEmpty, cleaned.count <= 180,
              !cleaned.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              now.timeIntervalSinceReferenceDate.isFinite, start >= now,
              (300...43200).contains(end.timeIntervalSince(start)) else { return nil }
        self.calendarID = calendarID; self.title = cleaned; self.start = start; self.end = end
    }
}

package struct CalendarReadPage: Sendable {
    package let window: CalendarReadWindow
    package let rows: [CalendarReadRow]
    package let additional: Int

    package static func preview(_ rows: [CalendarReadRow], in window: CalendarReadWindow) -> Self {
        let matched = rows.filter { window.includes(start: $0.start, end: $0.end) }
            .sorted { a, b in
                if a.start != b.start { return a.start < b.start }
                if a.end != b.end { return a.end < b.end }
                return a.title < b.title
            }
        return .init(window: window, rows: Array(matched.prefix(200)), additional: max(0, matched.count - 200))
    }
}
