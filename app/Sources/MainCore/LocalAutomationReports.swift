import Foundation
import MainDomain

/// Scheduled summaries operate only on confirmed, permitted local rows.
/// The persistent result contains aggregate signals, never raw titles.
enum LocalAutomationReports {
    static func calculate(_ kind: LocalAutomationKind, visible: [Record], allRows: [Record], owner: UUID,
                          grants: Grants, queued: Set<UUID>, connected: Bool, now: Date) -> LocalAutomationResult {
        guard grants.tasks, grants.memory else { return .denied }
        guard allRows.allSatisfy({ $0.owner == owner }), Set(allRows.map(\.id)).count == allRows.count,
              Set(visible.map(\.id)).count == visible.count else { return .unavailable }
        let current = Dictionary(uniqueKeysWithValues: allRows.map { ($0.id, $0) })
        guard visible.allSatisfy({ current[$0.id] == $0 }) else { return .unavailable }
        // Some authorized retrieval rows are derived/future observations. The
        // operational digest should omit those, not report a misleading zero
        // or fail because of an unrelated row.
        let visible = visible.filter { row in
            guard let data = row.current else { return false }
            return row.owner == owner && !queued.contains(row.id) &&
                !grants.blockedContext.contains(data.category) &&
                (connected || data.sensitivity == .device) && data.observed <= now &&
                data.derivedFrom.isEmpty && data.confidence != .outdated && data.confidence != .disputed &&
                (try? data.validate()) != nil
        }
        switch kind {
        case .dailyBrief:
            let brief = DayBrief.make(visible, available: connected || !visible.isEmpty, now: now)
            guard brief.available else { return .unavailable }
            let booking = (brief.nextBooking?.due)
                .map { "Текущий или ближайший видимый блок: " + Intent.dateText($0) + "." } ??
                "В доступном плане нет ближайшего блока на сегодня."
            return .complete("Открыто на сегодня: \(brief.openToday). Завершено сегодня: \(brief.completedToday). " +
                "Просрочено: \(brief.overdue). Без длительности: \(brief.noDuration). " + booking +
                "\nСводка по доступным локальным записям. Задачи и внешние сервисы не изменены.", grants: grants)
        case .deadlines:
            let week = WeekReview.make(allRows, owner: owner, grants: grants, queued: queued, connected: connected, now: now)
            guard week.snapshotAvailable else { return .unavailable }
            return .complete("Просрочено: \(week.overdue). До конца ближайших 7 календарных дней: \(week.nextDeadlines). " +
                "Учебных рисков: \(week.studyAtRisk). Проверены видимые задачи, предметы и открытые вакансии. " +
                "Сроки и задачи не изменены.", grants: grants)
        case .freeWindows:
            // A disconnected snapshot with no visible task is not evidence of
            // an empty plan. Even a confirmed plan may omit external events.
            guard connected || visible.contains(where: { $0.current?.isTask == true }) else { return .unavailable }
            guard let windows = freeWindows(visible, now: now) else { return .unavailable }
            let custom = visible.contains(where: { $0.current?.rules != nil })
            let header = "Незанятые отрезки сегодня по доступным записям: \(windows.count). " +
                (custom ? "Границы вашего плана." : "Предварительные границы по умолчанию (09:00–21:00).")
            let details = windows.prefix(5).map { Planner.interval($0.from, $0.until, showDate: false) + " · МСК" }
                .joined(separator: "\n")
            let rest = windows.count > 5 ? "\nОстальные отрезки — в разделе «План»." : ""
            return .complete(header + (details.isEmpty ? "" : "\n" + details) + rest +
                "\nУчтены видимые сохранённые блоки, дорога и перерывы; окна от 30 минут. " +
                "Это не гарантия фактической доступности; новые блоки и календарь не изменены.", grants: grants)
        case .goals:
            let review = GoalReview.make(allRows, owner: owner, grants: grants, queued: queued, connected: connected,
                                         confidential: false, now: now)
            guard review.available else { return .unavailable }
            let check = review.goals.filter(\.reviewDue).count
            let permitted = review.goals.filter(\.stepsAvailable)
            let steps = permitted.reduce(0) { $0 + $1.steps.count }
            let complete = permitted.reduce(0) { $0 + $1.completed }
            let overdue = permitted.reduce(0) { $0 + $1.overdue }
            let unplanned = permitted.reduce(0) { $0 + $1.unplanned }
            return .complete("Видимых целей: \(review.goals.count). Требуют пересмотра: \(check). " +
                "Подтверждённые шаги: \(complete)/\(steps) выполнено; просрочено: \(overdue); без времени: \(unplanned). " +
                "Недоступные и устаревшие связи не учитываются. Это счётчик задач, не процент достижения цели; записи не изменены.", grants: grants)
        }
    }

    struct Window: Equatable, Sendable {
        let from: Date
        let until: Date
    }

    /// The complement of actual booked intervals, with travel/return and
    /// trailing spacing. Never runs the auto-planner or suggests moving tasks.
    static func freeWindows(_ rows: [Record], now: Date) -> [Window]? {
        let rules = Schedule.rules(rows)
        guard (0..<1440).contains(rules.from), (1...1440).contains(rules.until),
              rules.from < rules.until, (0...90).contains(rules.buffer) else { return nil }
        let day = Schedule.day(now)
        let start = max(day.addingTimeInterval(Double(rules.from * 60)),
                        Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 60) * 60))
        let end = day.addingTimeInterval(Double(rules.until * 60))
        guard start < end else { return [] }
        var busy: [Window] = []
        for row in rows {
            guard let draft = row.current, draft.isTask,
                  let block = draft.done ? Schedule.returning(draft, now: now, gap: rules.buffer) : draft.booking,
                  let at = block.start, let until = block.end,
                  (5...720).contains(block.minutes), (0...180).contains(block.travel), (0...180).contains(block.travelBack)
            else { continue }
            let arrival = at.addingTimeInterval(-Double(block.travel * 60))
            let leaving = until.addingTimeInterval(Double((block.travelBack + rules.buffer) * 60))
            // Outward rounding prevents presenting a fractional occupied
            // minute as an entirely free minute in the HH:MM result.
            let a = max(start, Date(timeIntervalSince1970: floor(arrival.timeIntervalSince1970 / 60) * 60))
            let z = min(end, Date(timeIntervalSince1970: ceil(leaving.timeIntervalSince1970 / 60) * 60))
            if a < z { busy.append(.init(from: a, until: z)) }
        }
        var cursor = start, free: [Window] = []
        for block in busy.sorted(by: { $0.from == $1.from ? $0.until < $1.until : $0.from < $1.from }) {
            if block.from.timeIntervalSince(cursor) >= 30 * 60 { free.append(.init(from: cursor, until: block.from)) }
            cursor = max(cursor, block.until)
        }
        if end.timeIntervalSince(cursor) >= 30 * 60 { free.append(.init(from: cursor, until: end)) }
        return free
    }
}
