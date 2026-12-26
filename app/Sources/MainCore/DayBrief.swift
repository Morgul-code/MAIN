import Foundation
import MainDomain

/// Local operational overview: combine exact deadlines, real booked time
/// and module signals. Read only; never schedules or invents an obligation.
package struct DayBrief: Sendable {
    package struct Item: Equatable, Sendable {
        package let id: UUID
        package let title: String
        package let detail: String
        package let due: Date?
        let rank: Int
    }
    package let date: Date
    package let available: Bool
    package let completedToday: Int
    package let openToday: Int
    package let overdue: Int
    package let noDuration: Int
    package let nextBooking: Item?
    package let priorities: [Item]
    package let lastTraining: String?

    package static func isRequest(_ text: String) -> Bool {
        let q = text.normalized.trimmingCharacters(in: CharacterSet(charactersIn: "?!.,"))
        return ["/день", "сводка дня", "дай сводку дня", "покажи сводку дня", "что сейчас в приоритете",
                "что мне сейчас делать", "что самое важное сегодня", "дневная сводка"].contains(q)
    }

    package static func make(_ records: [Record], available: Bool, now: Date = Date()) -> Self {
        guard available, Set(records.map(\.id)).count == records.count,
              Set(records.map(\.owner)).count <= 1 else {
            return .init(date: now, available: false, completedToday: 0, openToday: 0, overdue: 0,
                         noDuration: 0, nextBooking: nil, priorities: [], lastTraining: nil)
        }
        let start = Schedule.day(now), end = Schedule.day(now, plus: 1), horizon = Schedule.day(now, plus: 3)
        var completed = 0, open = 0, late = 0, unknown = 0
        var bookings: [Item] = [], alerts: [Item] = []
        var training: (Date, String)?
        func make(_ row: Record, _ title: String, _ detail: String, _ due: Date?, _ rank: Int) -> Item {
            .init(id: row.id, title: title + " · " + Intent.reference(row), detail: detail, due: due, rank: rank)
        }
        for row in records {
            guard let d = row.current else { continue }
            if d.isTask {
                if d.done {
                    let before = row.history.lastIndex(where: { !$0.data.done })
                    let firstDone = before.map { $0 + 1 } ?? 0
                    if row.history.indices.contains(firstDone) {
                        let time = row.history[firstDone].saved
                        if time >= start && time <= now { completed += 1 }
                    }
                    continue
                }
                let dayDue = d.due.map { $0 < end } ?? false
                let booking = d.booking
                let bookedToday = booking?.start.map { $0 < end && (booking?.end ?? $0) > start } ?? false
                if dayDue || bookedToday { open += 1; if booking == nil { unknown += 1 } }
                if let due = d.due, due < now { late += 1 }
                if let b = booking, let from = b.start, let to = b.end, from < end, to > now {
                    bookings.append(make(row, d.text, (from <= now ? "Сейчас · до " + Planner.time(to) : "Начало " + Planner.time(from)) +
                        " · " + b.type.rawValue + " · дорога " + String(b.travel) + " мин в каждую сторону", from, from <= now ? 0 : 1))
                }
                if let due = d.due, due < end {
                    alerts.append(make(row, d.text, (due < now ? "Срок прошёл" : "Срок сегодня " + Planner.time(due)) +
                        (booking == nil ? " · длительность неизвестна" : ""), due, due < now ? 0 : 1))
                } else if d.priority == .high && !bookedToday {
                    alerts.append(make(row, d.text, "Высокий приоритет · не назначено на сегодня", d.due, 4))
                }
            } else if let c = d.course, c.result.risk == true || (c.deadline.map { $0 < horizon } ?? false) {
                let risk = c.result.risk == true ? "Ниже указанного порога" : "Ближайший учебный срок"
                alerts.append(make(row, d.text, "Учёба · " + risk, c.deadline, c.deadline.map { $0 < now } == true ? 0 : 2))
            } else if let v = d.vacancy, v.stage != .closed, v.stage != .offer,
                      v.stage == .interview || (v.deadline.map { $0 < horizon } ?? false) {
                let detail = v.stage == .interview ? "Подготовка к собеседованию" : "Проверь срок отклика"
                alerts.append(make(row, d.text, "Карьера · " + detail, v.deadline, v.deadline.map { $0 < now } == true ? 0 : 2))
            } else if let w = d.training, d.observed <= now, d.observed >= Schedule.day(now, plus: -2) {
                if training == nil || d.observed > training!.0 {
                    let detail = [w.minutes.map { "\($0) мин" }, w.load.map { "нагрузка \($0)/10" }, w.recovery.map { "восстановление \($0)/10" }].compactMap { $0 }.joined(separator: " · ")
                    training = (d.observed, d.text + " · " + Intent.dateText(d.observed) + (detail.isEmpty ? "" : " · " + detail))
                }
            }
        }
        func before(_ a: Item, _ b: Item) -> Bool {
            if a.rank != b.rank { return a.rank < b.rank }
            if a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
            return a.id.uuidString < b.id.uuidString
        }
        return .init(date: now, available: true, completedToday: completed, openToday: open, overdue: late,
                     noDuration: unknown, nextBooking: bookings.sorted(by: before).first,
                     priorities: Array(alerts.sorted(by: before).prefix(8)), lastTraining: training?.1)
    }

    package var text: String {
        guard available else { return "Сводка дня недоступна: нет подтверждённых локальных данных." }
        var lines = ["Сводка дня · " + String(Intent.dateText(date).prefix(10)) + " · МСК",
                     "Завершено сегодня: \(completedToday). Открытых на сегодня: \(openToday). Просрочено: \(overdue). Без длительности: \(noDuration)."]
        if let item = nextBooking { lines.append("Ближайшее событие: " + item.title + " · " + item.detail) }
        else { lines.append("В доступных записях нет текущего или ближайшего блока на сегодня.") }
        if !priorities.isEmpty {
            lines.append("Что требует внимания:")
            for (index, item) in priorities.enumerated() {
                let due = item.due.map { " · до " + Intent.dateText($0) } ?? ""
                lines.append("\(index+1). " + item.title + " · " + item.detail + due)
            }
        } else { lines.append("Срочных дел по доступным данным не найдено.") }
        if let lastTraining { lines.append("Последняя тренировка: " + lastTraining) }
        lines.append("По локальным записям. Задачи и внешние сервисы не изменены.")
        return lines.joined(separator: "\n")
    }
}
