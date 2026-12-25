import Foundation
import MainDomain

package struct GoalReview: Sendable {
    package struct Step: Identifiable, Sendable {
        package let record: Record
        package let done: Bool
        package let due: Date?
        package let blocked: Bool
        package let scheduled: Bool
        package var id: UUID { record.id }
    }
    package struct Goal: Identifiable, Sendable {
        package let record: Record
        package let reviewDue: Bool
        package let stepsAvailable: Bool
        package let steps: [Step]
        package let staleLinks: Int
        package let overdue: Int
        package let completed: Int
        package let unplanned: Int
        package var id: UUID { record.id }
    }
    package let available: Bool
    package let goals: [Goal]
    package let taskAccess: Bool

    /// A read-only view of current, authorized records. Unlike a retrieval
    /// context, the completion counter needs confirmed done task rows.
    package static func make(_ records: [Record], owner: UUID, grants: Grants, queued: Set<UUID>,
                             connected: Bool, confidential: Bool, now: Date = Date()) -> Self {
        guard grants.memory, records.allSatisfy({ $0.owner == owner }),
              Set(records.map(\.id)).count == records.count else {
            return .init(available: false, goals: [], taskAccess: false)
        }
        let permitted = records.filter { row in
            guard let d = row.current, !queued.contains(row.id), d.observed <= now,
                  !grants.blockedContext.contains(d.category), connected || d.sensitivity == .device,
                  !confidential || d.sensitivity == .device,
                  d.confidence != .outdated, d.confidence != .disputed,
                  d.derivedFrom.isEmpty, (try? d.validate()) != nil else { return false }
            return !d.isTask || grants.tasks
        }
        let index = Dictionary(uniqueKeysWithValues: permitted.map { ($0.id, $0) })
        var byGoal: [UUID: [Record]] = [:]
        for row in permitted {
            if let d = row.current, d.isTask, let id = d.booking?.related {
                byGoal[id, default: []].append(row)
            }
        }
        var goals: [Goal] = []
        for source in permitted {
            guard let goal = source.current, goal.kind == .goal else { continue }
            let reviewDue = goal.review.map { $0 <= now } ?? false
            let canReadSteps = grants.tasks && !reviewDue && goal.localContext
            var stale = 0, overdue = 0, completed = 0, unplanned = 0
            var steps: [Step] = []
            if canReadSteps {
                for row in byGoal[source.id] ?? [] {
                    guard let d = row.current, let booking = d.booking,
                          d.category == goal.category, d.sensitivity == goal.sensitivity else { continue }
                    // Do not attribute prior-version actions to a revised goal.
                    guard booking.relatedRevision == source.revision else { stale += 1; continue }
                    let blocked: Bool
                    if let id = booking.after, !d.done {
                        blocked = !(index[id]?.current.map { $0.isTask && $0.done && $0.sensitivity == d.sensitivity } ?? false)
                    } else { blocked = false }
                    if d.done { completed += 1 }
                    else {
                        if d.due.map({ $0 < now }) == true { overdue += 1 }
                        if booking.start == nil { unplanned += 1 }
                    }
                    steps.append(.init(record: row, done: d.done, due: d.due,
                                       blocked: blocked, scheduled: booking.start != nil))
                }
            }
            steps.sort {
                if $0.done != $1.done { return !$0.done }
                if $0.blocked != $1.blocked { return !$0.blocked }
                if $0.due != $1.due { return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
                return $0.id.uuidString < $1.id.uuidString
            }
            goals.append(.init(record: source, reviewDue: reviewDue, stepsAvailable: canReadSteps,
                               steps: steps, staleLinks: stale, overdue: overdue, completed: completed, unplanned: unplanned))
        }
        goals.sort {
            if $0.reviewDue != $1.reviewDue { return $0.reviewDue }
            if $0.overdue != $1.overdue { return $0.overdue > $1.overdue }
            return $0.id.uuidString < $1.id.uuidString
        }
        return .init(available: connected || !goals.isEmpty, goals: goals, taskAccess: grants.tasks)
    }

    package var text: String {
        guard available else { return "Сводка целей недоступна: нет подтверждённого доступного снимка." }
        var lines = ["Цели · локальные записи · \(goals.count). Требуют пересмотра: \(goals.filter(\.reviewDue).count)."]
        for goal in goals.prefix(10) {
            let title = goal.record.current?.text ?? ""
            var line = String(title.prefix(180)) + (title.count > 180 ? "…" : "") + " " + Intent.reference(goal.record)
            if goal.reviewDue { line += "\nНужно пересмотреть цель; шаги не оценивались." }
            else if !goal.stepsAvailable { line += "\nСвязанные шаги недоступны." }
            else {
                line += "\nШаги: выполнено \(goal.completed)/\(goal.steps.count), просрочено \(goal.overdue), без времени \(goal.unplanned)."
                if goal.staleLinks > 0 { line += " Прежняя версия цели: \(goal.staleLinks) связей не учтено." }
                if let step = goal.steps.first(where: { !$0.done && !$0.blocked }) {
                    line += "\nСледующий доступный шаг по записанным зависимостям: " + (step.record.current?.text ?? "") + " " + Intent.reference(step.record)
                } else if goal.steps.contains(where: { !$0.done }) { line += "\nЕсть неподтверждённые зависимости." }
            }
            lines.append(line)
        }
        if goals.count > 10 { lines.append("Ещё \(goals.count - 10) целей в разделе «План».") }
        lines.append("Счётчик учтённых задач, не процент достижения цели; неизвестные и недоступные записи не включены. Ничего не изменено.")
        return lines.joined(separator: "\n\n")
    }

    package static func isRequest(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/цели"
    }
}
