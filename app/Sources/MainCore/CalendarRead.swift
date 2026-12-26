import Foundation

/// Local and ephemeral calendar display. The interval ends at the beginning
/// of the eighth day (today and the following seven calendar days), not after
/// a fixed number of seconds: daylight-saving changes must not change its days.
package struct CalendarReadWindow: Equatable, Sendable {
    package let start: Date
    package let end: Date

    package init?(now: Date, calendar: Calendar = .current) {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 8, to: start), end > start else { return nil }
        self.start = start; self.end = end
    }

    package func includes(start: Date, end: Date) -> Bool {
        guard start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite,
              start <= end else { return false }
        if start == end { return self.start <= start && start < self.end }
        return start < self.end && self.start < end
    }
}

/// These fields are the entire read-only projection of an EventKit event.
/// Deliberately excludes identifiers, notes, URLs, locations and attendees.
package struct CalendarReadRow: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let title: String
    package let start: Date
    package let end: Date
    package let allDay: Bool

    package init(title: String?, start: Date, end: Date, allDay: Bool) {
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = cleaned.isEmpty ? "Без названия" : String(cleaned.prefix(300))
        self.start = start; self.end = end; self.allDay = allDay
    }
}

package struct CalendarReadPage: Sendable {
    package let rows: [CalendarReadRow]
    package let additional: Int

    package static func preview(_ rows: [CalendarReadRow], in window: CalendarReadWindow) -> Self {
        let matched = rows.filter { window.includes(start: $0.start, end: $0.end) }
            .sorted { a, b in
                if a.start != b.start { return a.start < b.start }
                if a.end != b.end { return a.end < b.end }
                return a.title < b.title
            }
        return .init(rows: Array(matched.prefix(200)), additional: max(0, matched.count - 200))
    }
}
