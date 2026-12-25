import Foundation
import MainDomain

/// Local dashboard snapshot. No provider, network refresh or writes.
package struct ModuleReviewScope: Sendable {
    package let records: [Record]
    package let available: Bool
    package let availableCategories: Set<MemoryCategory>

    package static func make(_ records: [Record], owner: UUID, grants: Grants, queued: Set<UUID>,
                             connected: Bool, confidential: Bool, now: Date) -> Self {
        guard grants.memory, records.allSatisfy({ $0.owner == owner }),
              Set(records.map(\.id)).count == records.count else { return .init(records: [], available: false, availableCategories: []) }
        let rows = UsableEvidence.rows(records, owner: owner, queued: queued, grants: grants,
                                       connected: connected, now: now)
            .filter { row in
                guard let d = row.current, d.observed <= now else { return false }
                return !confidential || d.sensitivity == .device
            }
        let categories = Set([MemoryCategory.career, .sport].filter { category in
            !grants.blockedContext.contains(category) &&
                (connected || rows.contains { $0.current?.category == category })
        })
        return .init(records: rows, available: !categories.isEmpty, availableCategories: categories)
    }
}

package struct CareerReview: Sendable {
    package struct Position: Identifiable, Sendable {
        package let record: Record
        package let stage: Stage
        package let priority: Priority
        package let deadline: Date?
        package let sourceConfirmedAt: Date?
        package let matched: [String]
        package let toCheck: [String]
        package var id: UUID { record.id }
    }
    package let available: Bool
    package let counts: [Stage: Int]
    package let active: Int
    package let overdue: Int
    package let dueWithin7: Int
    package let noDeadline: Int
    package let notRecentlyChecked: Int
    package let positions: [Position]

    package static func make(_ scope: ModuleReviewScope, now: Date = Date()) -> Self {
        var counts: [Stage: Int] = [:]
        var active = 0, overdue = 0, dueWithin7 = 0, noDeadline = 0, notRecentlyChecked = 0
        let horizon = Schedule.day(now, plus: 7)
        let freshness = Schedule.day(now, plus: -14)
        let skills = Set(scope.records.compactMap { row -> String? in
            guard let d = row.current, d.kind == .fact, d.category == .career,
                  d.topic.normalized == "навык", d.confidence == .verified, d.localContext,
                  d.derivedFrom.isEmpty, d.review.map({ $0 > now }) ?? true else { return nil }
            return d.text.normalized + "|" + d.sensitivity.rawValue
        })
        var positions: [Position] = []
        for row in scope.records {
            guard let d = row.current, d.category == .career, let job = d.vacancy else { continue }
            counts[job.stage, default: 0] += 1
            guard job.stage != .closed, job.stage != .offer else { continue }
            active += 1
            if let due = job.deadline {
                if due < now { overdue += 1 }
                else if due < horizon { dueWithin7 += 1 }
            } else { noDeadline += 1 }
            let checked = job.checked.flatMap { $0 <= now ? $0 : nil }
            if checked.map({ $0 < freshness }) ?? true { notRecentlyChecked += 1 }
            var seen = Set<String>(), matched: [String] = [], toCheck: [String] = []
            for skill in job.skills where seen.insert(skill.normalized).inserted {
                if skills.contains(skill.normalized + "|" + d.sensitivity.rawValue) { matched.append(skill) }
                else { toCheck.append(skill) }
            }
            positions.append(.init(record: row, stage: job.stage, priority: job.priority,
                                   deadline: job.deadline, sourceConfirmedAt: checked,
                                   matched: matched, toCheck: toCheck))
        }
        func rank(_ p: Position) -> Int {
            if let due = p.deadline, due < now { return 0 }
            if p.stage == .interview { return 1 }
            if let due = p.deadline, due < horizon { return 2 }
            return p.priority == .high ? 3 : 4
        }
        positions.sort {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            if $0.deadline != $1.deadline { return ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
            return $0.id.uuidString < $1.id.uuidString
        }
        return .init(available: scope.availableCategories.contains(.career), counts: counts, active: active, overdue: overdue,
                     dueWithin7: dueWithin7, noDeadline: noDeadline, notRecentlyChecked: notRecentlyChecked,
                     positions: positions)
    }
}

package struct TrainingReview: Sendable {
    package struct Metric: Equatable, Sendable {
        package let recorded: Int
        package let total: Int
        package var average: Decimal? {
            guard recorded > 0 else { return nil }
            var value = Decimal(total) / Decimal(recorded), rounded = Decimal()
            NSDecimalRound(&rounded, &value, 1, .plain)
            return rounded
        }
    }
    package struct Period: Equatable, Sendable {
        package let sessions: Int
        package let minutes: Metric
        package let load: Metric
        package let recovery: Metric
    }
    package struct Day: Identifiable, Sendable {
        package let date: Date
        package let sessions: Int
        package var id: Date { date }
    }
    package let available: Bool
    package let week: Period
    package let month: Period
    package let previousWeek: Period
    package let days: [Day]
    package let recent: [Record]

    package static func make(_ scope: ModuleReviewScope, now: Date = Date()) -> Self {
        let eligible = scope.records.filter {
            guard let d = $0.current, d.category == .sport, d.training != nil else { return false }
            return d.observed <= now
        }.sorted {
            let a = $0.current?.observed ?? .distantPast, b = $1.current?.observed ?? .distantPast
            return a == b ? $0.id.uuidString < $1.id.uuidString : a > b
        }
        func rows(from start: Date, before end: Date? = nil) -> [Record] {
            eligible.filter { row in
                guard let observed = row.current?.observed else { return false }
                return observed >= start && (end.map { observed < $0 } ?? true)
            }
        }
        func summary(_ records: [Record]) -> Period {
            let sessions = records.compactMap { $0.current?.training }
            func metric(_ key: KeyPath<Training, Int?>) -> Metric {
                let values = sessions.compactMap { $0[keyPath: key] }
                return .init(recorded: values.count, total: values.reduce(0, +))
            }
            return .init(sessions: sessions.count, minutes: metric(\.minutes),
                         load: metric(\.load), recovery: metric(\.recovery))
        }
        let weekStart = Schedule.day(now, plus: -6)
        let weekRows = rows(from: weekStart)
        let monthRows = rows(from: Schedule.day(now, plus: -29))
        let previous = rows(from: Schedule.day(now, plus: -13), before: weekStart)
        let days = (0..<7).map { offset -> Day in
            let day = Schedule.day(weekStart, plus: offset)
            return .init(date: day, sessions: weekRows.filter {
                $0.current.map { Schedule.day($0.observed) == day } ?? false
            }.count)
        }
        return .init(available: scope.availableCategories.contains(.sport), week: summary(weekRows), month: summary(monthRows),
                     previousWeek: summary(previous), days: days, recent: Array(monthRows.prefix(10)))
    }
}

package enum ModuleReviewQuery: Sendable {
    case career, training

    package static func match(_ input: String) -> Self? {
        switch input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "/карьера": .career
        case "/тренировки": .training
        default: nil
        }
    }

    package func text(_ scope: ModuleReviewScope, now: Date = Date()) -> String {
        switch self {
        case .career:
            let review = CareerReview.make(scope, now: now)
            guard review.available else { return "Сводка карьеры недоступна: нет подтверждённого доступного снимка." }
            var lines = ["Карьера · локальные записи",
                         "Активных: \(review.active) · просрочено: \(review.overdue) · срок в ближайшие 7 календарных дней: \(review.dueWithin7).",
                         "Без срока: \(review.noDeadline) · без свежей отметки проверки: \(review.notRecentlyChecked)."]
            lines += Stage.allCases.map { $0.rawValue + " · " + String(review.counts[$0] ?? 0) }
            lines += review.positions.prefix(8).map { p in
                let check = p.toCheck.isEmpty ? "нет непроверенных указанных навыков" : p.toCheck.joined(separator: ", ")
                return (p.record.current?.text ?? "") + " " + Intent.reference(p.record) + " · " + p.stage.rawValue +
                    " · " + (p.deadline.map(Intent.dateText) ?? "без срока") + "\nПроверить: " + check
            }
            if review.positions.count > 8 { lines.append("Остальные записи в разделе «Карьера» · \(review.positions.count - 8).") }
            lines.append("Этапы со слов владельца. Отсутствие подтверждённого навыка не доказывает его отсутствие.")
            return lines.joined(separator: "\n\n")
        case .training:
            let review = TrainingReview.make(scope, now: now)
            guard review.available else { return "Сводка тренировок недоступна: нет подтверждённого доступного снимка." }
            func period(_ title: String, _ p: TrainingReview.Period) -> String {
                title + ": \(p.sessions) записей; \(p.minutes.total) мин по \(p.minutes.recorded)/\(p.sessions). " +
                    "Нагрузка: " + (p.load.average.map { String(describing:$0) } ?? "нет данных") + " (\(p.load.recorded)/\(p.sessions)); " +
                    "восстановление: " + (p.recovery.average.map { String(describing:$0) } ?? "нет данных") + " (\(p.recovery.recorded)/\(p.sessions))."
            }
            return ["Тренировки · локальный журнал",
                    period("7 дней", review.week), period("Предыдущие 7 дней", review.previousWeek),
                    period("30 дней", review.month), "Только записанные длительности и субъективные оценки; пропуски не нули. Не медицинская оценка."].joined(separator: "\n\n")
        }
    }
}
