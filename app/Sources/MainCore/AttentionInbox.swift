import Foundation

/// Presentation of a checked source page. Does not read the journal, persist,
/// fetch, or dispatch actions. Host retains authority over each reviewed ACK.
package struct AttentionInboxGroup: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let pendingIDs: Set<UUID>
    package let rows: [ObservationEvent]
    package let reasons: [AttentionReason]
    package let level: AttentionLevel
    package let needsThought: Bool
    package var nextStep: String { AttentionInbox.nextStep(reasons) }
    package var visibleRows: [ObservationEvent] {
        Array((rows.filter { pendingIDs.contains($0.id) } +
               rows.filter { !pendingIDs.contains($0.id) }).prefix(20))
    }
    package var visiblePendingIDs: Set<UUID> {
        Set(visibleRows.map(\.id)).intersection(pendingIDs)
    }
}

package enum AttentionInbox {
    /// Reject mismatched or duplicate references, cross-source rows, and
    /// groups with no pending events. Already acknowledged context remains
    /// visible when it explains a group, but is never passed to ACK.
    package static func groups(status: ObservationSourceStatus, entries: [ObservationJournalEntry],
                               assessment: AttentionAssessment) -> [AttentionInboxGroup]? {
        guard status.health == .ready, entries.count <= 4096,
              entries.allSatisfy({ $0.event.scope == status.scope && $0.event.valid }),
              Set(entries.map(\.event.id)).count == entries.count else { return nil }
        let pending = Set(entries.filter { !$0.acknowledged }.map(\.event.id))
        guard pending == assessment.processedIDs else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.event.id, $0.event) })
        let available = Set(byID.keys)
        var seen = Set<UUID>(), output: [AttentionInboxGroup] = []
        for group in assessment.groups {
            let ids = Set(group.eventIDs), ack = ids.intersection(pending)
            guard !ids.isEmpty, ids.count == group.eventIDs.count, ids.isSubset(of: available),
                  seen.isDisjoint(with: ids), !ack.isEmpty,
                  let id = group.eventIDs.min(by: { $0.uuidString < $1.uuidString }) else { return nil }
            seen.formUnion(ids)
            let rows = group.eventIDs.compactMap { byID[$0] }.sorted {
                if $0.observedAt != $1.observedAt { return $0.observedAt > $1.observedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            output.append(.init(id: id, pendingIDs: ack, rows: rows, reasons: group.reasons,
                                level: group.level, needsThought: group.needsThought))
        }
        guard pending.isSubset(of: seen) else { return nil }
        return output.sorted {
            if $0.level != $1.level { return $0.level.rawValue > $1.level.rawValue }
            if $0.rows[0].observedAt != $1.rows[0].observedAt { return $0.rows[0].observedAt > $1.rows[0].observedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
    package static func reason(_ reason: AttentionReason) -> String {
        switch reason {
        case .urgent: "Срочный сигнал"
        case .deadlineNear: "Срок в ближайшие 24 часа"
        case .overdue: "Заданный срок прошёл"
        case .important: "Высокий приоритет"
        case .goal: "Связано с целью"
        case .scheduleConflict: "Пересечение интервалов"
        case .repeatedProblem: "Повторяющаяся проблема"
        case .interpretation: "Нужна интерпретация"
        case .localGradeBelowThreshold: "Локальный расчёт ниже заданного порога"
        case .trainingDiaryGap: "Давно нет записи в доступном дневнике"
        case .goalReviewDue: "Наступил заданный срок пересмотра цели"
        }
    }
    package static func nextStep(_ reasons: [AttentionReason]) -> String {
        let values = Set(reasons)
        if values.contains(.scheduleConflict) { return "Сверь интервалы в исходном плане; реши, какие записи оставить или перенести." }
        if values.contains(.overdue) || values.contains(.deadlineNear) { return "Проверь заданный срок и текущее состояние в источнике; выбери ближайший конкретный шаг." }
        if values.contains(.localGradeBelowThreshold) { return "Открой формулу предмета и сверь оценки и веса; это локальный прогноз, не официальная оценка." }
        if values.contains(.trainingDiaryGap) { return "Проверь дневник и при необходимости добавь пропущенную запись. Сигнал не оценивает реальные тренировки." }
        if values.contains(.goalReviewDue) { return "Открой цель, сверь прогресс и при необходимости уточни следующий шаг." }
        if values.contains(.repeatedProblem) || values.contains(.interpretation) { return "Сверь связанные метаданные с источником; реши, нужен ли дополнительный анализ. Модель не вызывалась." }
        return "Открой источник, сверь записи и при необходимости отметь эту группу просмотренной."
    }
    package static func kind(_ kind: ObservationKind) -> String {
        switch kind {
        case .deadline, .courseDeadline, .goalStepDeadline: "Срок"
        case .taskChanged: "Задача"
        case .appointment: "Блок времени"
        case .message: "Сообщение"
        case .problem: "Проблема"
        case .activity: "Запись активности"
        case .financialChange: "Финансовое изменение"
        case .training, .trainingRecorded: "Запись тренировки"
        case .dialogue: "Запись диалога"
        case .githubRepository: "Репозиторий"
        case .githubIssue: "GitHub Issue"
        case .githubPullRequest: "GitHub PR"
        case .courseChanged: "Предмет"
        case .courseThresholdRisk: "Локальный расчёт"
        case .trainingDiaryGap: "Пробел в доступном дневнике"
        case .goalChanged, .goalReview: "Цель"
        }
    }
}
