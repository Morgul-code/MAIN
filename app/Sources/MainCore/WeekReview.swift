import Foundation
import MainDomain

/// Local, deterministic review of a confirmed snapshot. No model, inferred
/// completion, external refresh, automatic scheduling or mutation.
package struct WeekReview: Sendable {
    package struct Alert: Identifiable, Sendable {
        package let record: Record
        package let detail: String
        package let urgent: Bool
        package let date: Date?
        package var id: UUID { record.id }
    }
    package let from: Date
    package let through: Date
    package let horizon: Date
    package let completed: Int
    package let open: Int
    package let overdue: Int
    package let nextDeadlines: Int
    package let unplanned: Int
    package let unknownDuration: Int
    package let studyAtRisk: Int
    package let gradeUnknown: Int
    package let careerActive: Int
    package let interviews: Int
    package let trainings: Int
    package let recordedTrainingMinutes: Int
    package let trainingWithoutDuration: Int
    package let alerts: [Alert]
    package let omitted: Int
    package let snapshotAvailable: Bool

    /// A completed task is not "active", so the review cannot simply reuse
    /// the inference view. Inspect only currently permitted snapshot rows.
    /// No history text is exposed; past versions are used only for the last
    /// transition to completed.
    package static func make(_ records: [Record], owner: UUID, grants: Grants,
                             queued: Set<UUID>, connected: Bool,
                             confidential: Bool = false, now: Date = Date()) -> Self {
        let start = Schedule.day(now, plus: -6)
        let end = Schedule.day(now, plus: 7)
        let identityOK = records.allSatisfy { $0.owner == owner } &&
            Set(records.map(\.id)).count == records.count
        let permitted = identityOK ? records.filter { row in
            guard let d = row.current, !queued.contains(row.id),
                  !grants.blockedContext.contains(d.category),
                  (d.isTask ? grants.tasks : grants.memory),
                  connected || d.sensitivity == .device,
                  !confidential || d.sensitivity == .device,
                  d.confidence != .outdated, d.confidence != .disputed,
                  d.review.map({ $0 > now }) ?? true,
                  (try? d.validate()) != nil else { return false }
            return true
        } : []
        let index = Dictionary(uniqueKeysWithValues: permitted.map { ($0.id, $0) })
        let eligible = permitted.filter { row in
            guard let d = row.current else { return false }
            // Only confirmed, same-scope sources can support related tasks.
            // A linked source can have changed since the task was created.
            guard d.derivedFrom.isEmpty else { return false }
            if let parent = d.booking?.related {
                guard let p = index[parent], let source = p.current,
                      source.active, source.localContext,
                      source.category == d.category, source.sensitivity == d.sensitivity,
                      p.revision == d.booking?.relatedRevision else { return false }
            }
            return true
        }
        var completed = 0, open = 0, overdue = 0, nextDeadlines = 0
        var unplanned = 0, unknownDuration = 0, studyAtRisk = 0, gradeUnknown = 0
        var careerActive = 0, interviews = 0, trainings = 0, recordedTrainingMinutes = 0
        var trainingWithoutDuration = 0
        var alerts: [Alert] = []
        func deadline(_ due: Date?, _ row: Record, _ label: String) {
            guard let due, due < end else { return }
            if due < now { overdue += 1 }
            else { nextDeadlines += 1 }
            alerts.append(.init(record: row, detail: label + " · " +
                                (due < now ? "срок прошёл" : "до " + Intent.dateText(due)),
                                urgent: due < now, date: due))
        }
        for row in eligible {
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
                open += 1
                if d.booking?.start == nil { unplanned += 1 }
                if d.booking == nil { unknownDuration += 1 }
                deadline(d.due, row, "Задача")
            } else if let course = d.course {
                let result = course.result
                if result.risk == true {
                    studyAtRisk += 1
                    alerts.append(.init(record: row, detail: "Учёба · ниже указанного порога",
                                        urgent: true, date: course.deadline))
                } else if result.risk == nil { gradeUnknown += 1 }
                // A course may have both a grade risk and a deadline.
                deadline(course.deadline, row, "Учёба")
            } else if let job = d.vacancy, job.stage != .closed, job.stage != .offer {
                careerActive += 1
                if job.stage == .interview { interviews += 1 }
                deadline(job.deadline, row, "Карьера")
            } else if let training = d.training, d.observed >= start, d.observed <= now {
                trainings += 1
                if let minutes = training.minutes { recordedTrainingMinutes += minutes }
                else { trainingWithoutDuration += 1 }
            }
        }
        // Keep one actionable row per source, combining multiple distinct
        // risks without double-counting it in the list.
        let grouped = Dictionary(grouping: alerts, by: \.id)
        let sorted = grouped.values.compactMap { items -> Alert? in
            guard let first = items.first else { return nil }
            return .init(record: first.record, detail: items.map(\.detail).joined(separator: " · "),
                         urgent: items.contains(where: \.urgent),
                         date: items.compactMap(\.date).min())
        }.sorted {
            if $0.urgent != $1.urgent { return $0.urgent }
            if $0.date != $1.date { return ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
            return $0.id.uuidString < $1.id.uuidString
        }
        return .init(from: start, through: now, horizon: end, completed: completed, open: open,
                     overdue: overdue, nextDeadlines: nextDeadlines, unplanned: unplanned,
                     unknownDuration: unknownDuration, studyAtRisk: studyAtRisk, gradeUnknown: gradeUnknown,
                     careerActive: careerActive, interviews: interviews, trainings: trainings,
                     recordedTrainingMinutes: recordedTrainingMinutes, trainingWithoutDuration: trainingWithoutDuration,
                     alerts: sorted, omitted: records.count - eligible.count,
                     snapshotAvailable: identityOK && (connected || !eligible.isEmpty))
    }

    package var text: String {
        guard snapshotAvailable else { return "Недельная сводка недоступна: нет подтверждённого снимка. Ничего не изменено." }
        let visible = alerts.prefix(12)
        var lines = [
            "Недельная сводка · " + String(Intent.dateText(from).prefix(10)) + "–" +
                String(Intent.dateText(through).prefix(10)) + " · МСК",
            "Задачи: завершено за 7 календарных дней · \(completed); открыто · \(open). Без времени начала · \(unplanned); без длительности · \(unknownDuration).",
            "Сроки: просрочено · \(overdue); до конца ближайших 7 календарных дней · \(nextDeadlines). Учтены задачи, предметы и открытые вакансии.",
            "Учёба: ниже порога · \(studyAtRisk); данных для оценки риска недостаточно · \(gradeUnknown).",
            "Карьера: активных вакансий · \(careerActive); на этапе собеседования · \(interviews).",
            "Борьба: записано тренировок · \(trainings); известная длительность · \(recordedTrainingMinutes) мин; без длительности · \(trainingWithoutDuration)."
        ]
        lines += visible.map { ($0.record.current?.text ?? "") + " " + Intent.reference($0.record) + " · " + $0.detail }
        if alerts.count > visible.count { lines.append("Ещё \(alerts.count - visible.count) предупреждений в плане.") }
        if omitted > 0 { lines.append("Не учтено записей (нет доступа, подтверждения или свежей версии) · \(omitted).") }
        lines.append("Только локальная сводка записей; это не подтверждение фактического выполнения. Ничего не изменено.")
        return lines.joined(separator: "\n\n")
    }

    package static func isRequest(_ text: String) -> Bool {
        ["/неделя", "итоги недели", "сводка недели", "покажи сводку недели"].contains(
            text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "!?."))).lowercased())
    }
}
