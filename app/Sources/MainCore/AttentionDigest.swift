import Foundation

/// A deterministic, bounded metadata summary. No prompts, raw event content,
/// auto-acknowledgment, interpretation claims or notification side effects.
package enum AttentionDigest {
    package static func matches(_ text: String) -> Bool {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q == "/внимание" || q == "/внимание обновить"
    }
    package static func requestsRefresh(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/внимание обновить"
    }
    package static func render(status: ObservationSourceHealth, pending: Int, assessment: AttentionAssessment) -> String {
        switch status {
        case .disabled: return "Наблюдение за задачами выключено. Настройки → Наблюдение: включи источник. Запрос модели не выполнялся."
        case .idle: return "Источник включён, но ещё не обработан. Введи /внимание обновить. Запрос модели не выполнялся."
        case .failed: return "Последняя проверка не завершилась. Данные могут быть устаревшими. /внимание обновить повторит только локальную проверку."
        case .ready: break
        }
        let groups = assessment.groups.sorted { lhs, rhs in
            if lhs.level.rawValue != rhs.level.rawValue { return lhs.level.rawValue > rhs.level.rawValue }
            return lhs.reasons.map(\.rawValue).joined() < rhs.reasons.map(\.rawValue).joined()
        }
        let labels: [AttentionReason: String] = [
            .urgent: "Срочно", .deadlineNear: "Срок приближается", .overdue: "Срок просрочен",
            .important: "Важная задача", .goal: "Связано с целью", .scheduleConflict: "Конфликт расписания",
            .repeatedProblem: "Повторяющаяся проблема", .interpretation: "Нужно осмыслить",
            .localGradeBelowThreshold: "Локальный расчёт ниже заданного порога",
            .trainingDiaryGap: "Давно нет записи в доступном дневнике", .goalReviewDue: "Срок пересмотра цели"
        ]
        let urgentCount = groups.filter { $0.level == .urgent }.count
        let significant = groups.filter { $0.level != .routine }
        var lines = ["Внимание MAIN · локальные задачи и план",
                     "Неподтверждённых событий: \(max(0, pending)); срочных групп: \(urgentCount)."]
        for group in significant.prefix(6) {
            let reasons = group.reasons.compactMap { labels[$0] }.joined(separator: ", ")
            lines.append("• " + (reasons.isEmpty ? "Требует обзора" : reasons) + " · событий: " + String(group.eventIDs.count))
            lines.append("  Следующий шаг: " + AttentionInbox.nextStep(group.reasons))
        }
        if significant.isEmpty { lines.append("В этом локальном журнале нет новых значимых сигналов. Это не означает, что все дела выполнены.") }
        if significant.count > 6 { lines.append("Показано не более шести групп; полный обзор в Настройки → Наблюдение.") }
        lines.append("Только локальные метаданные. Ничего не подтверждено, не изменено и не отправлено модели.")
        return lines.joined(separator: "\n")
    }
}
