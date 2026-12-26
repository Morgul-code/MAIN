import Foundation
import MainDomain

/// A fact-only briefing over the confirmed, locally displayable records.
/// It never invokes a model, plans new appointments, polls a connector or
/// makes a mutation. Free windows describe the visible LOCAL agenda only.
package struct MorningBriefing: Sendable {
    package struct Entry: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let revision: Int
        package let title: String
        package let kind: Kind
        package let time: Date?
        package let detail: String
        package let late: Bool
    }

    package struct Slot: Identifiable, Equatable, Sendable {
        package let start: Date
        package let end: Date
        package var id: Date { start }
        package var minutes: Int { max(0, Int(end.timeIntervalSince(start) / 60)) }
    }

    package enum ChangeReason: String, CaseIterable, Sendable {
        case created = "Добавлено"
        case updated = "Изменено"
        case completed = "Отмечено выполненным"
        case deadlinePassed = "Срок прошёл"
        case windowPassed = "Время блока прошло"
    }

    package struct Change: Identifiable, Equatable, Sendable {
        package let entry: Entry
        package let reasons: [ChangeReason]
        package let at: Date
        package var id: UUID { entry.id }
    }

    package let date: Date
    package let since: Date?
    package let available: Bool
    package let taskDataAvailable: Bool
    package let memoryDataAvailable: Bool
    package let deviceOnly: Bool
    package let customDayRules: Bool
    package let dayRules: DayRules
    package let overdueCount: Int
    package let openTodayCount: Int
    package let completedTodayCount: Int
    package let noDurationCount: Int
    package let meetings: [Entry]
    package let deadlines: [Entry]
    package let focusCandidates: [Entry]
    package let moduleSignals: [Entry]
    package let windows: [Slot]
    package let changes: [Change]

    /// Treat the checkpoint as a read cursor, not a notification delivery
    /// receipt. Do not compare timestamps after rollback or permission change.
    package struct Checkpoint: Codable, Equatable, Sendable {
        package let viewedAt: Date
        let grants: Grants

        package init(viewedAt: Date, grants: Grants) {
            self.viewedAt = viewedAt
            self.grants = grants
        }

        package func date(for current: Grants, now: Date) -> Date? {
            grants == current && viewedAt <= now &&
                viewedAt.timeIntervalSince1970.isFinite ? viewedAt : nil
        }
    }

    package static func make(_ records: [Record], taskDataAvailable: Bool, memoryDataAvailable: Bool,
                             deviceOnly: Bool, previous: Date?, now: Date = Date()) -> Self {
        let since = previous.flatMap { $0 <= now && $0.timeIntervalSince1970.isFinite ? $0 : nil }
        let unique = Set(records.map(\.id)).count == records.count && Set(records.map(\.owner)).count <= 1
        let visible = unique ? records.filter {
            guard let d = $0.current, $0.updated <= now,
                  !deviceOnly || d.sensitivity == .device,
                  (d.isTask ? taskDataAvailable : memoryDataAvailable),
                  d.confidence != .outdated, d.confidence != .disputed,
                  d.review.map({ $0 > now }) ?? true,
                  (try? d.validate()) != nil else { return false }
            return true
        } : []
        let taskAvailable = unique && taskDataAvailable
        let memoryAvailable = unique && memoryDataAvailable
        let available = taskAvailable || memoryAvailable
        let rules = Schedule.rules(visible)
        let custom = visible.contains { $0.current?.rules != nil }
        let start = Schedule.day(now)
        let end = Schedule.day(now, plus: 1)
        let horizon = Schedule.day(now, plus: 7)
        var meetings: [Entry] = [], deadlines: [Entry] = [], focus: [Entry] = [], changes: [Change] = []
        var signals: [Entry] = []
        var recoverySignal: Entry?
        var overdue = 0, today = 0, completed = 0, missingDuration = 0
        var busy: [Booking] = []
        let byID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })

        func entry(_ row: Record, _ d: Draft, time: Date?, detail: String, late: Bool = false) -> Entry {
            .init(id: row.id, revision: row.revision, title: d.text, kind: d.kind,
                  time: time, detail: detail, late: late)
        }

        func completedAt(_ row: Record) -> Date? {
            guard row.current?.done == true else { return nil }
            let index = row.history.lastIndex(where: { !$0.data.done }).map { $0 + 1 } ?? 0
            return row.history.indices.contains(index) ? row.history[index].saved : nil
        }

        func effectiveDue(_ d: Draft) -> Date? {
            if d.isTask { return d.done ? nil : d.due }
            if let course = d.course { return course.deadline }
            if let vacancy = d.vacancy, vacancy.stage != .closed, vacancy.stage != .offer { return vacancy.deadline }
            if d.kind == .goal && d.active { return d.review }
            return nil
        }

        for row in visible {
            guard let d = row.current else { continue }
            let due = effectiveDue(d)
            let booked = d.booking
            let bookedToday = d.isTask && !d.done && booked?.start.map { $0 < end && (booked?.end ?? $0) > start } == true
            let canComplete = d.booking?.after.map { byID[$0]?.current?.done == true } ?? true
            if d.isTask {
                if let at = completedAt(row), at >= start, at <= now { completed += 1 }
                if let returning = Schedule.returning(d, now: now, gap: rules.buffer) { busy.append(returning) }
                if !d.done {
                    if due.map({ $0 < now }) == true { overdue += 1 }
                    if due.map({ $0 < end }) == true || bookedToday {
                        today += 1
                        if booked == nil { missingDuration += 1 }
                    }
                    if let b = booked, let from = b.start, let until = b.end {
                        // Retain every confirmed interval even if the task is
                        // blocked by an unavailable prerequisite.
                        busy.append(b)
                        if from < end, until > start {
                            let when = until <= now ? "Время прошло · " :
                                       from <= now ? "Сейчас · " : ""
                            let travel = b.travel > 0 || b.travelBack > 0 ? " · " + b.travelDescription : ""
                            meetings.append(entry(row, d, time: from,
                                detail: when + Planner.interval(from, until) + " · " + b.type.rawValue + travel,
                                late: until <= now))
                        }
                    }
                    if canComplete && (due.map({ $0 < end }) == true || d.priority == .high) && !bookedToday {
                        let description = due.map { value in
                            value < now ? "Просроченная задача" : value < end ? "Срок сегодня" : "Высокий приоритет"
                        } ?? "Высокий приоритет"
                        focus.append(entry(row, d, time: due,
                                           detail: description + (booked == nil ? " · нет длительности" : ""),
                                           late: due.map({ $0 < now }) == true))
                    }
                }
            }

            if !d.isTask {
                if let course = d.course, course.result.risk == true {
                    signals.append(entry(row, d, time: course.deadline,
                                         detail: "Учёба · ниже указанного порога"))
                }
                if let vacancy = d.vacancy, vacancy.stage == .interview {
                    signals.append(entry(row, d, time: vacancy.deadline,
                                         detail: "Карьера · этап собеседования"))
                }
                if let workout = d.training, let recovery = workout.recovery, recovery <= 3,
                   d.observed <= now, d.observed >= Schedule.day(now, plus: -1),
                   d.observed > (recoverySignal?.time ?? .distantPast) {
                    recoverySignal = entry(row, d, time: d.observed,
                                           detail: "Последняя отмеченная низкая оценка восстановления: \(recovery)/10")
                }
            }

            if let due, due < horizon {
                let description: String
                if d.isTask { description = "Задача" }
                else if let course = d.course { description = course.result.risk == true ? "Учёба · ниже порога" : "Учёба" }
                else if d.vacancy != nil { description = "Карьера" }
                else { description = "Цель · срок пересмотра" }
                deadlines.append(entry(row, d, time: due, detail: description, late: due < now))
            }

            if let since {
                var reasons: [ChangeReason] = []
                var times: [Date] = []
                func mark(_ reason: ChangeReason, at: Date) {
                    if at > since && at <= now { reasons.append(reason); times.append(at) }
                }
                if let doneAt = completedAt(row), doneAt > since {
                    mark(.completed, at: doneAt)
                } else if row.created > since {
                    mark(.created, at: row.created)
                } else {
                    mark(.updated, at: row.updated)
                }
                if let due, due < now { mark(.deadlinePassed, at: due) }
                if d.isTask && !d.done, let until = booked?.end, until < now {
                    mark(.windowPassed, at: until)
                }
                if !reasons.isEmpty, let at = times.max() {
                    changes.append(.init(entry: entry(row, d, time: due ?? booked?.start,
                                                      detail: d.kind.rawValue,
                                                      late: reasons.contains(.deadlinePassed)),
                                         reasons: reasons, at: at))
                }
            }
        }

        func timeOrder(_ a: Entry, _ b: Entry) -> Bool {
            let at = a.time ?? .distantFuture, bt = b.time ?? .distantFuture
            if at != bt { return at < bt }
            return a.id.uuidString < b.id.uuidString
        }
        if let recoverySignal {
            // A newer report with recovered status supersedes an old warning.
            let newerWorkout = visible.contains { row in
                guard let draft = row.current else { return false }
                return draft.training != nil && draft.observed <= now &&
                    draft.observed > (recoverySignal.time ?? .distantPast)
            }
            if !newerWorkout { signals.append(recoverySignal) }
        }
        let windows = taskAvailable ? freeWindows(busy, rules: rules, now: now) : []
        return .init(date: now, since: since, available: available, taskDataAvailable: taskAvailable,
                     memoryDataAvailable: memoryAvailable, deviceOnly: deviceOnly,
                     customDayRules: custom, dayRules: rules, overdueCount: overdue,
                     openTodayCount: today, completedTodayCount: completed, noDurationCount: missingDuration,
                     meetings: meetings.sorted(by: timeOrder), deadlines: deadlines.sorted(by: timeOrder),
                     focusCandidates: focus.sorted(by: timeOrder), moduleSignals: signals.sorted(by: timeOrder),
                     windows: windows,
                     changes: changes.sorted {
                         $0.at == $1.at ? $0.id.uuidString < $1.id.uuidString : $0.at > $1.at
                     })
    }

    private static func freeWindows(_ bookings: [Booking], rules: DayRules, now: Date) -> [Slot] {
        guard (0..<1440).contains(rules.from), (1...1440).contains(rules.until),
              rules.from < rules.until, (0...90).contains(rules.buffer) else { return [] }
        let day = Schedule.day(now)
        // Round outward so a label such as 10:30 never implies a few free
        // seconds before an actual departure or after the current time.
        func ceilMinute(_ d: Date) -> Date { Date(timeIntervalSince1970: ceil(d.timeIntervalSince1970 / 60) * 60) }
        func floorMinute(_ d: Date) -> Date { Date(timeIntervalSince1970: floor(d.timeIntervalSince1970 / 60) * 60) }
        let first = max(ceilMinute(now), day.addingTimeInterval(Double(rules.from) * 60))
        let last = day.addingTimeInterval(Double(rules.until) * 60)
        guard first < last else { return [] }
        let occupied = bookings.compactMap { booking -> Slot? in
            guard let start = booking.start, let end = booking.end,
                  (5...720).contains(booking.minutes), (0...180).contains(booking.travel),
                  (0...180).contains(booking.travelBack) else { return nil }
            let from = max(first, floorMinute(start.addingTimeInterval(-Double(booking.travel) * 60)))
            let to = min(last, ceilMinute(end.addingTimeInterval(Double(booking.travelBack + rules.buffer) * 60)))
            return from < to ? Slot(start: from, end: to) : nil
        }.sorted { $0.start < $1.start }
        var result: [Slot] = [], cursor = first
        for interval in occupied {
            if interval.start > cursor {
                let gap = Slot(start: cursor, end: interval.start)
                if gap.minutes >= 15 { result.append(gap) }
            }
            cursor = max(cursor, interval.end)
        }
        if cursor < last {
            let gap = Slot(start: cursor, end: last)
            if gap.minutes >= 15 { result.append(gap) }
        }
        return result
    }
}
