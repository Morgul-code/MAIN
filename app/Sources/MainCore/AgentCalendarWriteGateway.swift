import Foundation

/// Internal typed adapter. Native implementation checks EventKit and saves
/// only the explicit event; a mock implementation can test every boundary.
enum AgentCalendarCommitResult: Equatable {
    case verified
    case notSent
    case uncertain
}

@MainActor protocol AgentCalendarCommitter {
    func resolve(_ expected: AgentCalendarWriteTarget) -> AgentCalendarWriteTarget?
    func duplicate(_ draft: CalendarCreateDraft) throws -> Bool
    func commit(_ draft: CalendarCreateDraft, expected: AgentCalendarWriteTarget) -> AgentCalendarCommitResult
}

@MainActor enum AgentCalendarWriteGateway {
    static func perform(_ preview: AgentServiceWritePreview, lock: any AgentServiceWriteLock,
                        writer: any AgentCalendarCommitter, authorized: @escaping @MainActor () -> Bool,
                        now: @escaping @MainActor () -> Date = { .now }) -> AgentServiceWriteReceipt {
        func answer(_ status: AgentServiceWriteStatus, _ message: String, retained: Bool = false) -> AgentServiceWriteReceipt {
            .init(preview: preview, status: status, message: message, lockRetained: retained)
        }
        guard case .calendarCreate(let expected, let title, let start, let end) = preview.payload,
              authorized(), !Task.isCancelled, preview.payload.valid(now: now()),
              let draft = CalendarCreateDraft(calendarID: expected.calendarID, title: title, start: start, end: end, now: now()),
              writer.resolve(expected) == expected
        else { return answer(.notSent, AgentServiceWriteIssue.changed.errorDescription!) }
        do {
            guard try !writer.duplicate(draft) else { return answer(.notSent, AgentServiceWriteIssue.existing.errorDescription!) }
        } catch { return answer(.notSent, "Не удалось сверить выбранный календарь; событие не создано.") }
        let ticket: UUID
        do { ticket = try lock.begin(.calendarCreate) }
        catch {
            let pending = (error as? AgentServiceWriteIssue) == .pending
            return answer(.notSent, pending ? AgentServiceWriteIssue.pending.errorDescription! : "Локальное хранилище недоступно; событие не создано.",
                          retained: pending)
        }
        func release() -> Bool {
            do { try lock.finish(.calendarCreate, id: ticket); return true }
            catch { return false }
        }
        func notSent(_ message: String) -> AgentServiceWriteReceipt {
            let released = release()
            return answer(.notSent, message + (released ? "" : " Локальная блокировка осталась."), retained: !released)
        }
        // Recheck target identity, chosen-set binding (via authorized), exact
        // duplicate, and future interval directly before the single save.
        guard authorized(), !Task.isCancelled, preview.payload.valid(now: now()),
              writer.resolve(expected) == expected else {
            return notSent(AgentServiceWriteIssue.changed.errorDescription!)
        }
        do {
            guard try !writer.duplicate(draft) else { return notSent(AgentServiceWriteIssue.existing.errorDescription!) }
        } catch { return notSent("Не удалось повторно сверить календарь; событие не создано.") }
        guard authorized(), !Task.isCancelled else { return notSent("Создание отменено до записи.") }
        switch writer.commit(draft, expected: expected) {
        case .verified:
            let released = release()
            return answer(.confirmed, "Одно событие сохранено и проверено в системном Calendar. Синхронизация Google/iCloud не проверялась." +
                          (released ? "" : " Локальная блокировка осталась; сначала проверь Calendar."),
                          retained: !released)
        case .notSent:
            return notSent("Календарь или разрешение изменились до сохранения. Запись не выполнялась.")
        case .uncertain:
            return answer(.uncertain, "EventKit не подтвердил точное сохранённое событие. Возможно, оно уже создано; проверь Calendar вручную. Повтора не было.", retained: true)
        }
    }
}
