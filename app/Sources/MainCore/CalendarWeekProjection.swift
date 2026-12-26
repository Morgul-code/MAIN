import Foundation

/// The grid is a truthful projection of the same capped local read snapshot.
/// Multi-day events retain the original UUID in every day's slice; importing
/// from the agenda always copies the original row, not a truncated fragment.
package struct CalendarDaySlice: Identifiable, Sendable {
    package let row: CalendarReadRow
    package let visibleStart: Date
    package let visibleEnd: Date
    package let continuesBefore: Bool
    package let continuesAfter: Bool
    package var id: UUID { row.id }
}

package struct CalendarWeekDay: Identifiable, Sendable {
    package let start: Date
    package let end: Date
    package let events: [CalendarDaySlice]
    package var id: Date { start }
}

package enum CalendarWeekProjection {
    package static func days(_ page: CalendarReadPage) -> [CalendarWeekDay] {
        let calendar = page.window.calendar
        var start = page.window.start
        var days: [CalendarWeekDay] = []
        while start < page.window.end && days.count < 8 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: start) else { break }
            let end = min(calendar.startOfDay(for: next), page.window.end)
            guard end > start else { break }
            let events = page.rows.compactMap { row -> CalendarDaySlice? in
                // Half-open intervals, including a zero-length event only on
                // the day containing its exact timestamp.
                let intersects = row.start == row.end ? (start <= row.start && row.start < end) :
                    (row.start < end && start < row.end)
                guard intersects else { return nil }
                return .init(row: row, visibleStart: max(start, row.start), visibleEnd: min(end, row.end),
                             continuesBefore: row.start < start, continuesAfter: row.end > end)
            }.sorted { a, b in
                if a.row.allDay != b.row.allDay { return a.row.allDay }
                if a.visibleStart != b.visibleStart { return a.visibleStart < b.visibleStart }
                if a.row.start != b.row.start { return a.row.start < b.row.start }
                return a.row.title < b.row.title
            }
            days.append(.init(start: start, end: end, events: events))
            // Advance from the next actual day boundary, not a fixed 86,400 sec.
            start = end
        }
        return days
    }

    /// Deterministic palette slot keyed to the displayed calendar source, not
    /// Swift's per-process randomized hash. Labels remain visible independently
    /// of color, since distinct sources may share one of these seven colors.
    package static func colorSlot(source: String?) -> Int {
        guard let source, !source.isEmpty else { return 0 }
        var hash: UInt32 = 2166136261
        for byte in source.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        return Int(hash % 7)
    }
}
