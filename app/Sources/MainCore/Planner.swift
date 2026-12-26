import Foundation
import MainDomain

package struct PlannedItem: Identifiable, Sendable {
    package let record: Record
    package let booking: Booking
    package let suggestion: Bool
    package let reason: String
    package var id: UUID { record.id }
    package func mutation(origin: Origin = .dialogue) throws -> Mutation {
        guard suggestion, var d = record.current, !booking.fixed, booking.start != nil else { throw DomainError.fixed }
        d.audience = nil
        d.booking = booking
        d.booking?.reason = String(reason.prefix(240))
        return .init(.editTask, data: d, existing: record, origin: origin)
    }
}

package struct Agenda: Sendable {
    package var items: [PlannedItem] = []
    package var notices: [String] = []
    private static let noticeLimit = 10
    package private(set) var missingDurations: [UUID: Int] = [:]
    mutating func askDuration(_ record: Record, label: String) {
        if notices.count < Self.noticeLimit { missingDurations[record.id] = record.revision }
        notices.append("\(label) · Сколько минут займёт задача?")
    }
    package var rules = DayRules()
    package var custom = false
    package var days = 1
    package var date = Schedule.day(.now)

    package var text: String {
        let first = Planner.dateLabel(date)
        let last = Planner.dateLabel(Schedule.day(date, plus: days - 1))
        var lines = [days == 1 ? "План дня · \(first) · МСК" : "План на \(days) дней · \(first)–\(last) · МСК"]
        lines.append("\(Planner.clock(rules.from))–\(Planner.clock(rules.until)) · перерыв \(rules.buffer) мин" +
                     (custom ? "" : " · предварительные границы"))
        for item in items.prefix(35) {
            guard let d = item.record.current, let start = item.booking.start, let end = item.booking.end else { continue }
            let crossesDay = Schedule.day(start) != Schedule.day(end)
            let showDate = days != 1 || crossesDay || Schedule.day(start) != date
            let interval = Planner.interval(start, end, showDate: showDate)
            lines.append("\(interval)  \(d.text) \(Intent.reference(item.record))\n" +
                         (item.suggestion ? "Предложение · " : "") + item.reason)
        }
        if items.isEmpty { lines.append("На это время блоков нет.") }
        if items.count > 35 { lines.append("Показано 35 из \(items.count) блоков. Полный список в разделе «План».") }
        if items.contains(where: \.suggestion) { lines.append("Подтвердите подходящие окна в разделе «План» или напишите «Найди время для …».") }
        lines += notices.prefix(Self.noticeLimit)
        if notices.count > Self.noticeLimit {
            lines.append("Показано \(Self.noticeLimit) из \(notices.count) предупреждений. Откройте раздел «План», чтобы увидеть остальные.")
        }
        return lines.joined(separator: "\n\n")
    }
}

package enum Planner {
    package static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
    package static func time(_ value: Date) -> String { clock(Schedule.minute(value)) }

    package static func dateLabel(_ value: Date) -> String { String(Intent.dateText(value).prefix(10)) }

    package static func interval(_ start: Date, _ end: Date, showDate: Bool = false) -> String {
        let crossesDay = Schedule.day(start) != Schedule.day(end)
        let first = showDate || crossesDay ? dateLabel(start) + " " + time(start) : time(start)
        let last = crossesDay ? dateLabel(end) + " " + time(end) : time(end)
        return first + "–" + last
    }

    private static func rank(_ draft: Draft, now: Date, rules: DayRules, records: [Record], blocked: Int) -> (Int, String) {
        var value = draft.priority == .high ? 35 : draft.priority == .normal ? 15 : 0
        var why: [String] = []
        if draft.priority == .high { why.append("высокий приоритет") }
        if blocked > 0 {
            value += min(45, 20 + 5 * blocked)
            why.append("от выполнения зависят другие задачи · " + String(blocked))
        }
        if let due = draft.due {
            let days = due.timeIntervalSince(now) / 86400
            value += days <= 1 ? 110 : days <= 3 ? 55 : days <= 7 ? 25 : 5
            why.append("срок " + Intent.dateText(due))
        }
        if rules.focus == draft.category {
            value += 12
            why.append("фокус на категории «\(rules.focus.rawValue)»")
        }
        if let id = draft.booking?.related, let source = records.first(where: { $0.id == id })?.current {
            if source.course?.result.risk == true {
                value += 30
                why.append("балл ниже заданного порога")
            }
            if source.vacancy?.priority == .high || source.vacancy?.stage == .interview {
                value += 22
                why.append("приоритетная подготовка к отклику или интервью")
            }
            if source.kind == .goal {
                value += 12
                why.append("шаг к долгосрочной цели")
            }
            if source.training != nil {
                value += 8
                why.append("цель из дневника борьбы")
            }
        }
        if why.isEmpty { why.append("свободное окно с запасом") }
        return (value, why.joined(separator: ", "))
    }

    static func place(_ booking: Booking, due: Date?, day: Date, now: Date,
                              rules: DayRules, busy: [Booking]) -> Booking? {
        var start = max(day.addingTimeInterval(Double(rules.from + booking.travel) * 60),
                        now.addingTimeInterval(Double(booking.travel * 60)), booking.earliest ?? .distantPast)
        var b = booking
        func arrival(_ b: Booking) -> Date { (b.start ?? .distantFuture).addingTimeInterval(-Double(b.travel * 60)) }
        for other in busy.sorted(by: { arrival($0) < arrival($1) }) {
            b.start = Date(timeIntervalSince1970: ceil(start.timeIntervalSince1970 / 300) * 300)
            if let end = other.end, Schedule.overlaps(b, other, gap: rules.buffer) {
                start = end.addingTimeInterval(Double(other.travelBack + booking.travel + rules.buffer) * 60)
            }
        }
        b.start = Date(timeIntervalSince1970: ceil(start.timeIntervalSince1970 / 300) * 300)
        guard let proposed = b.start, Schedule.day(proposed) == day,
              Schedule.fits(b, due: due, rules: rules) else { return nil }
        return b
    }

    package static func plan(_ records: [Record], date: Date, days: Int = 1, now: Date = Date(),
                             moving: UUID? = nil, reason: String? = nil, duration: Int? = nil) -> Agenda {
        let span = max(1, min(days, 7)), start = Schedule.day(date), end = Schedule.day(date, plus: span)
        let rules = Schedule.rules(records)
        var agenda = Agenda(rules: rules, custom: records.contains { $0.current?.rules != nil }, days: span, date: start)
        let recent = records.compactMap(\.current).filter {
            $0.training != nil && $0.observed <= now && now.timeIntervalSince($0.observed) <= 86400
        }.max { $0.observed < $1.observed }
        let conserve = (recent?.training?.recovery ?? 10) <= 3
        if conserve && start == Schedule.day(now) && rules.maximum > 1 {
            agenda.notices.append("Вы отметили низкое восстановление. Предлагаю на сегодня на один гибкий блок меньше. Сохранённые дела остаются на месте.")
        }
        var busy: [Booking] = []
        var recentTravel: [(id: UUID, block: Booking)] = []
        var queue: [(item: Record, booking: Booking, score: Int, why: String)] = []
        let waiting = Dictionary(grouping: records.compactMap { row -> UUID? in
            guard let d = row.current, !d.done else { return nil }
            return d.booking?.after
        }, by: { $0 })
        for record in records {
            guard let d = record.current, d.isTask else { continue }
            if d.done {
                if let block = Schedule.returning(d, now: now, gap: rules.buffer) {
                    recentTravel.append((record.id, block))
                }
                continue
            }
            if let id = d.booking?.after {
                let prerequisite = records.first { $0.id == id }?.current
                if prerequisite?.done != true {
                    let name = prerequisite?.text ?? "предыдущую задачу"
                    agenda.notices.append("«\(d.text)» · Сначала завершите «\(name)».")
                    continue
                }
            }
            var candidate = d.booking
            if let id = d.booking?.related, let source = records.first(where: { $0.id == id }), let parent = source.current {
                let closed = parent.vacancy?.stage == .closed || parent.vacancy?.stage == .offer
                let newDeadline = parent.course?.deadline ?? parent.vacancy?.deadline
                let staleGoal = parent.kind == .goal && (!parent.active || parent.review.map { $0 <= now } == true)
                if closed || staleGoal || ((parent.course != nil || parent.vacancy != nil) && newDeadline != d.due) {
                    agenda.notices.append("«\(d.text)» · Изменился статус или дедлайн исходной записи. Сверьте задачу перед переносом.")
                    if d.booking?.start == nil || (d.booking?.fixed != true &&
                        ((d.booking?.end ?? .distantPast) <= now || moving == record.id)) { continue }
                }
                // Refresh the source version only on a new suggestion, never a saved task.
                candidate?.relatedRevision = source.revision
            }
            if let b = d.booking, let at = b.start, let until = b.end,
               b.fixed || (moving != record.id && until > now) {
                if at < end && until > start && (busy.contains(where: { Schedule.overlaps(b, $0, gap: rules.buffer) })
                    || !Schedule.fits(b, due: d.due, rules: rules)) {
                    agenda.notices.append("«\(d.text)» · После синхронизации есть конфликт времени. Проверьте блоки вручную.")
                }
                busy.append(b)
                if at < end && until > start {
                    let travel = b.travel > 0 || b.travelBack > 0 ? " · " + b.travelDescription : ""
                    agenda.items.append(.init(record: record, booking: b, suggestion: false,
                        reason: b.type.rawValue + travel + (b.reason.isEmpty ? "" : " · " + b.reason)))
                }
                continue
            }
            if let previous = d.booking, let ended = previous.end, ended <= now, now.timeIntervalSince(ended) < 450 * 60 {
                recentTravel.append((record.id, previous))
            }
            if let moving, record.id != moving { continue }
            let label = "«\(d.text)» \(Intent.reference(record))"
            guard let b = candidate ?? (record.id == moving ? duration.map { Booking($0) } : nil) else {
                agenda.askDuration(record, label: label)
                continue
            }
            if let due = d.due, due < max(now, start) {
                agenda.notices.append("\(label) · Срок прошёл. Какой новый срок допустим?")
                continue
            }
            if let earliest = b.earliest, earliest >= end { continue }
            let (priority, why) = rank(d, now: now, rules: rules, records: records, blocked: waiting[record.id]?.count ?? 0)
            let missed = b.end.map { $0 <= now } ?? false
            queue.append((record, b, priority + (missed ? 5 : 0), (missed ? "прошлое окно истекло · " : "") + why))
        }
        queue.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let a = $0.item.current?.due ?? .distantFuture, b = $1.item.current?.due ?? .distantFuture
            return a == b ? $0.item.id.uuidString < $1.item.id.uuidString : a < b
        }
        for entry in queue {
            guard let d = entry.item.current else { continue }
            let b = entry.booking
            let returning = recentTravel.compactMap { $0.id == entry.item.id ? nil : $0.block }
            var placed = false
            var dayAvailable = false
            for offset in 0..<span {
                let day = Schedule.day(date, plus: offset)
                let count = busy.filter { !$0.fixed && $0.start.map { Schedule.day($0) == day } == true }.count
                let limit = conserve && day == Schedule.day(now) ? max(1, rules.maximum - 1) : rules.maximum
                guard count < limit else { continue }
                dayAvailable = true
                guard let chosen = place(b, due: d.due, day: day, now: now, rules: rules, busy: busy + returning)
                else { continue }
                let why = (reason.map { $0 + " · " } ?? "") + entry.why
                agenda.items.append(.init(record: entry.item, booking: chosen, suggestion: true, reason: why))
                busy.append(chosen)
                placed = true
                break
            }
            if !placed {
                let note = dayAvailable ?
                    "Нет окна на \(b.minutes) мин с учётом срока и отдыха. Разбить задачу или изменить доступность?" :
                    "Достигнут лимит гибких блоков. Посмотрите план на следующую дату."
                agenda.notices.append("«\(d.text)» \(Intent.reference(entry.item)) · " + note)
            }
        }
        agenda.items.sort { ($0.booking.start ?? .distantFuture) < ($1.booking.start ?? .distantFuture) }
        return agenda
    }

    package static func conflict(_ draft: Draft, in records: [Record], ignoring id: UUID? = nil, now: Date = Date()) -> String? {
        guard let b = draft.booking, b.start != nil else { return nil }
        let rules = Schedule.rules(records)
        if let clash = records.first(where: { item in
            guard item.id != id, let d = item.current,
                  let other = d.done ? Schedule.returning(d, now: now, gap: rules.buffer) : d.booking else { return false }
            return Schedule.overlaps(b, other, gap: rules.buffer)
        }), let other = clash.current {
            let proposed = "«\(draft.text)» пересекается с «\(other.text)» с учётом дороги и перерыва."
            if !b.fixed, let requested = b.start {
                let busy = records.compactMap { row -> Booking? in
                    guard row.id != id, let d = row.current else { return nil }
                    return d.done ? Schedule.returning(d, now: now, gap: rules.buffer) : d.booking
                }
                let existing = records.first { $0.id == id }
                var later = b
                later.earliest = max(requested, b.earliest ?? .distantPast)
                for offset in 0...1 {
                    guard let next = place(later, due: draft.due, day: Schedule.day(requested, plus: offset),
                                           now: now, rules: rules, busy: busy), let time = next.start else { continue }
                    var copy = draft
                    copy.booking?.start = time
                    let op = Mutation(existing == nil ? .createTask : .editTask, data: copy, existing: existing)
                    if (try? Schedule.validate(op, records: records, now: now)) != nil {
                        return proposed + " Ближайшее свободное окно после этого времени · " +
                            Intent.dateText(time) + " на \(next.minutes) мин. Ничего не изменено."
                    }
                }
            }
            let advice = other.booking?.fixed == true ?
                "Оставить обязательный блок и выбрать другое время для «\(draft.text)»? Если оба события обязательны, уточните, с кем согласовать изменение." :
                "Можно перенести гибкий блок «\(other.text)» или выбрать другое время для нового события."
            return proposed + " \(advice) Ничего не изменено."
        }
        return nil
    }

    package static func evening(_ records: [Record], now: Date = Date()) -> String {
        eveningSummary(records, now: now).text
    }

    static func eveningSummary(_ records: [Record], now: Date) -> (text: String, movable: Record?) {
        let from = Schedule.day(now), until = Schedule.day(now, plus: 1)
        let tasks = records.filter { $0.current?.isTask == true }
        let finished = tasks.filter { r in
            guard r.current?.done == true else { return false }
            let when = r.history.last(where: { !$0.data.done })?.number ?? 0
            guard let saved = r.history.first(where: { $0.number > when })?.saved else { return false }
            return saved >= from && saved < until
        }
        let remaining = tasks.filter {
            guard let d = $0.current, !d.done else { return false }
            let overlapsToday = d.booking.flatMap { block in
                block.start.flatMap { start in block.end.map { end in start < until && end > from } }
            } ?? false
            return d.due.map { $0 < until } == true || overlapsToday
        }.sorted { ($0.current?.due ?? .distantFuture) < ($1.current?.due ?? .distantFuture) }
        func titles(_ items: [Record]) -> String {
            guard !items.isEmpty else { return "нет записей" }
            let shown = items.prefix(10).compactMap { $0.current?.text }.joined(separator: ", ")
            return shown + (items.count > 10 ? " · ещё \(items.count - 10) (раздел «Задачи»)" : "")
        }
        let movable = remaining.first { $0.current?.booking?.fixed == false }
        let next: String
        if let d = movable?.current {
            next = "Что помешало закончить «\(d.text)»? На какое время перенести? Например, «из-за поездки, завтра в 15:00»."
        } else if let d = remaining.first?.current {
            next = "Проверьте статус дела «\(d.text)» и отметьте его, если оно завершено."
        } else {
            next = "На сегодня можно остановиться. Завтра проверьте ближайший срок."
        }
        return ("Готово за день · \(titles(finished))\nБез отметки о выполнении · \(titles(remaining))\n\(next)", movable)
    }
}
