import Foundation
import MainDomain

package struct TaskTriage: Sendable {
    package enum Filter: String, CaseIterable, Sendable {
        case overdue = "Просрочено", today = "Сегодня", blocked = "Заблокировано"
        case unscheduled = "Без времени", all = "Все открытые"
    }
    package struct Item: Identifiable, Sendable {
        package let record: Record
        package let overdue: Bool
        package let today: Bool
        package let missingTime: Bool
        package let missingDuration: Bool
        package let blockedDependency: Bool
        package let staleSource: Bool
        package let due: Date?
        package let priority: Priority
        package var id: UUID { record.id }
        package var blocked: Bool { blockedDependency || staleSource }
        package var labels: [String] {
            var values: [String] = []
            if overdue { values.append("Просрочено") }
            if today { values.append("Сегодня") }
            if blockedDependency { values.append("Зависимость не подтверждена") }
            if staleSource { values.append("Проверьте связанный источник") }
            if missingDuration { values.append("Нет длительности") }
            else if missingTime { values.append("Нет времени") }
            return values
        }
    }
    package let available: Bool
    package let items: [Item]

    package func rows(_ filter: Filter) -> [Item] {
        items.filter {
            switch filter {
            case .overdue: $0.overdue
            case .today: $0.today
            case .blocked: $0.blocked
            case .unscheduled: $0.missingTime
            case .all: true
            }
        }
    }

    /// The local task list may inspect current confirmed done tasks as
    /// dependency proofs, but never treats an inaccessible row as done.
    package static func make(_ records: [Record], owner: UUID, grants: Grants, queued: Set<UUID>,
                             connected: Bool, confidential: Bool, now: Date = Date()) -> Self {
        guard grants.tasks, records.allSatisfy({ $0.owner == owner }),
              Set(records.map(\.id)).count == records.count else { return .init(available: false, items: []) }
        let permitted = records.filter { row in
            guard let d = row.current, !queued.contains(row.id), d.observed <= now,
                  !grants.blockedContext.contains(d.category), connected || d.sensitivity == .device,
                  !confidential || d.sensitivity == .device,
                  d.confidence != .outdated && d.confidence != .disputed,
                  d.derivedFrom.isEmpty, (try? d.validate()) != nil else { return false }
            return d.isTask || grants.memory
        }
        let index = Dictionary(uniqueKeysWithValues: permitted.map { ($0.id, $0) })
        let start = Schedule.day(now), end = Schedule.day(now, plus: 1)
        var items: [Item] = []
        for row in permitted {
            guard let d = row.current, d.isTask, !d.done else { continue }
            let overdue = d.due.map { $0 < now } ?? false
            let dueToday = d.due.map { $0 >= now && $0 < end } ?? false
            let scheduledToday = d.booking.flatMap { b in
                b.start.flatMap { at in b.end.map { until in at < end && until > start && until > now } }
            } ?? false
            let blocked: Bool
            if let id = d.booking?.after {
                blocked = !(index[id]?.current.map { $0.isTask && $0.done && $0.sensitivity == d.sensitivity } ?? false)
            } else { blocked = false }
            let stale: Bool
            if let parent = d.booking?.related {
                if let source = index[parent], let data = source.current {
                    let closed = data.vacancy.map { [.offer,.closed].contains($0.stage) } ?? false
                    stale = source.revision != d.booking?.relatedRevision || !data.active || closed ||
                        !data.localContext || data.category != d.category || data.sensitivity != d.sensitivity ||
                        (data.review.map { $0 <= now } ?? false) ||
                        ![Kind.course, .job, .workout, .goal].contains(data.kind)
                } else { stale = true }
            } else { stale = false }
            items.append(.init(record: row, overdue: overdue, today: dueToday || scheduledToday,
                               missingTime: d.booking?.start == nil, missingDuration: d.booking == nil,
                               blockedDependency: blocked, staleSource: stale, due: d.due, priority: d.priority))
        }
        func rank(_ item: Item) -> Int {
            if item.overdue { return 0 }
            if item.today { return 1 }
            if item.blocked { return 2 }
            if item.priority == .high { return 3 }
            return item.missingTime ? 4 : 5
        }
        func priority(_ p: Priority) -> Int {
            switch p { case .high: 0; case .normal: 1; case .low: 2 }
        }
        items.sort {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            if $0.blocked != $1.blocked { return !$0.blocked }
            if $0.due != $1.due { return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
            if $0.priority != $1.priority { return priority($0.priority) < priority($1.priority) }
            return $0.id.uuidString < $1.id.uuidString
        }
        return .init(available: connected || permitted.contains { $0.current?.isTask == true }, items: items)
    }

    package var text: String {
        guard available else { return "Разбор задач недоступен: нет подтверждённого доступного снимка." }
        var lines = ["Оперативный разбор задач · локальные записи",
                     Filter.allCases.map { $0.rawValue + ": " + String(rows($0).count) }.joined(separator: " · ")]
        for item in items.prefix(12) {
            var line = (item.record.current?.text ?? "") + " " + Intent.reference(item.record)
            if let due = item.due { line += " · " + Intent.dateText(due) }
            if !item.labels.isEmpty { line += "\n" + item.labels.joined(separator: " · ") }
            lines.append(line)
        }
        if items.count > 12 { lines.append("Ещё \(items.count - 12) открытых задач в разделе «Задачи».") }
        lines.append("Категории могут пересекаться. Только доступные записи; порядок — обзор, не подтверждение свободного времени. Ничего не изменено.")
        return lines.joined(separator: "\n\n")
    }

    package static func isRequest(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/приоритеты"
    }
}
