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

/// Direct owner requests for the local task list. Match whole utterances,
/// not the mere mention of a task, so quoted commands, edits, questions about
/// another service and unrelated discussions never become local reads.
package enum LocalTaskQuery: Equatable, Sendable {
    case open, today, overdue, overdueAndToday

    package static func match(_ input: String) -> Self? {
        guard input.count <= 200,
              !input.contains(where: { $0.isNewline || "\"«»“”`".contains($0) }) else { return nil }
        var q = input.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!? "))
        q = q.replacingOccurrences(of: #"[, ]+"#, with: " ", options: .regularExpression)
        q = q.replacingOccurrences(of: #"^(?:(?:так|ну|мэйн|майн|давай|пожалуйста|попробуй|можешь|можно|а ну|а) +)+"#,
                                   with: "", options: .regularExpression)
        q = q.replacingOccurrences(of: #" +(?:пожалуйста|что там видно|что там есть|что видно|что есть|что у меня там|посмотрим что там)$"#,
                                   with: "", options: .regularExpression)
        switch q {
        case "/задачи": return .open
        case "/задачи сегодня": return .today
        case "/задачи просрочено": return .overdue
        default: break
        }
        // Bounded grammar for viewing a list, not arbitrary task actions.
        let verb = #"(?:покажи|посмотри|посмотреть|просмотри|просмотреть|проверь|проверить|выведи|вывести|открой|открыть|перечисли|назови|дай|скажи|расскажи|показать)"#
        let prefix = #"(?:(?:мои|моих|у меня|в майн|в мэйн|в main|мне|все|всех|открытые|открытых|актуальные|актуальных|незавершенные|незавершенных|невыполненные|невыполненных|просроченные|просроченных|на сегодня|сегодняшние|сегодняшних|просроченные и сегодняшние|просроченных и сегодняшних) )*"#
        let scope = #"(?: (?:у меня|мои|в main|в майн|в мэйн|сегодня|на сегодня|просроченные|просрочено|на сегодня и просроченные|просроченные и на сегодня|с просроченными|и просроченные))*"#
        let list = #"(?:задачи|задач|дела|дел)"#
        let patterns = [
            "^(?:" + verb + " )?(?:список )?" + prefix + list + scope + "$",
            "^" + prefix + list + scope + " " + verb + "$",
            "^(?:какие|сколько) " + prefix + list + scope + "(?: (?:есть|осталось|остались|записаны))?$",
            "^(?:что|какие задачи) (?:там )?(?:у меня |мне )?(?:есть |осталось |остались )?(?:по задачам|из задач|в задачах|на сегодня в задачах)$",
            "^(?:что|какие задачи) (?:видно|есть|записано) (?:в моих задачах|в задачах|в списке задач|по задачам)$"
        ]
        guard patterns.contains(where: { Intent.capture($0, q) != nil }) else { return nil }
        let overdue = q.contains("просроч")
        let today = q.contains("сегодня")
        return overdue && today ? .overdueAndToday : overdue ? .overdue : today ? .today : .open
    }

    /// Read + recommend is one local, deterministic command. Match the list
    /// portion using the same closed grammar; never infer a broader scope
    /// from a mention of another service, person's tasks, edits or quotes.
    package static func recommendation(_ input: String) -> Self? {
        guard input.count <= 200, !input.contains(where: { $0.isNewline || "\"«»“”`;".contains($0) }) else { return nil }
        let q = input.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,!? "))
            .replacingOccurrences(of: #"[, ]+"#, with: " ", options: .regularExpression)
        let suffix = #"^(.*?) (?:и|затем) (?:посоветуй|предложи|подскажи|скажи|порекомендуй) (?:мне )?(?:с чего (?:мне )?начать|из чего начать|с какой задачи начать|какую задачу (?:сделать|выбрать|взять) первой|что делать первым|что сделать сначала)$"#
        guard let list = Intent.capture(suffix, q)?.first else { return nil }
        return match(list)
    }

    package func rows(in review: TaskTriage, now: Date = Date()) -> [TaskTriage.Item] {
        let dueToday = Schedule.day(now)
        let nextDay = Schedule.day(now, plus: 1)
        func today(_ item: TaskTriage.Item) -> Bool {
            // Include overdue tasks whose deadline was earlier today, as well
            // as still current bookings; identify overdue entries explicitly.
            item.today || (item.due.map { $0 >= dueToday && $0 < nextDay } ?? false)
        }
        switch self {
        case .open: return review.items
        case .today: return review.items.filter(today)
        case .overdue: return review.rows(.overdue)
        case .overdueAndToday: return review.items.filter { $0.overdue || today($0) }
        }
    }

    package func answer(_ review: TaskTriage, now: Date = Date()) -> String {
        guard review.available else { return "Задачи MAIN сейчас недоступны: нет разрешённого подтверждённого снимка. Это не означает, что задач нет. Ничего не отправлено модели." }
        let title: String
        switch self {
        case .open: title = "Открытые задачи"
        case .today: title = "Задачи на сегодня"
        case .overdue: title = "Просроченные задачи"
        case .overdueAndToday: title = "Просроченные и задачи на сегодня"
        }
        let rows = rows(in: review, now: now)
        var lines = ["\(title) MAIN · \(rows.count)"]
        if rows.isEmpty { lines.append("В доступных локальных записях таких открытых задач нет.") }
        for item in rows.prefix(30) {
            guard let d = item.record.current else { continue }
            var line = "○ \(Intent.reference(item.record)) · \(d.text)"
            if let due = item.due { line += " · срок \(Intent.dateText(due))" }
            if let start = d.booking?.start { line += " · начало \(Intent.dateText(start))" }
            if item.overdue { line += " · просрочено" }
            lines.append(line)
        }
        if rows.count > 30 { lines.append("Ещё \(rows.count - 30) · откройте раздел «Задачи».") }
        lines.append("Показаны только доступные записи MAIN. Задачи внешних сервисов здесь есть только после импорта. Ничего не изменено; запрос и список не отправлены модели.")
        return lines.joined(separator: "\n")
    }
}
