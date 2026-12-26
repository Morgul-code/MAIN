import Foundation

/// Caller supplies profile-scoped, stable event and subject IDs and the
/// timestamp at which that specific metadata version first appeared.
/// Raw provider IDs are neither journaled nor sent to thought/action.
package struct ObservationIdentity: Sendable {
    package let eventID, subjectID: UUID
    package let observedAt: Date
    package init(eventID: UUID, subjectID: UUID, observedAt: Date) {
        self.eventID = eventID; self.subjectID = subjectID; self.observedAt = observedAt
    }
}
package enum ObservationProjection {
    /// Explicit snapshots only. Missing rows do not imply completion or deletion.
    package static func todoist(_ snapshot: TodoistSnapshot, scope: ObservationScope,
                                identity: (TodoistTask) -> ObservationIdentity?) -> [ObservationEvent] {
        guard scope.source == .todoist else { return [] }
        return snapshot.tasks.prefix(200).compactMap { task in
            guard let key = identity(task) else { return nil }
            let event = ObservationEvent(id: key.eventID, scope: scope, subject: key.subjectID,
                kind: .taskChanged, observedAt: key.observedAt,
                priority: task.priority >= 3 ? .important : .routine,
                dueAt: task.deadlineAt ?? task.dueAt)
            return event.valid ? event : nil
        }
    }
    package static func gmail(_ inbox: GmailInbox, scope: ObservationScope,
                              identity: (GmailHeader) -> ObservationIdentity?) -> [ObservationEvent] {
        guard scope.source == .gmail else { return [] }
        return inbox.messages.prefix(200).filter(\.unread).compactMap { message in
            guard let key = identity(message) else { return nil }
            let event = ObservationEvent(id: key.eventID, scope: scope, subject: key.subjectID, kind: .message,
                observedAt: key.observedAt, priority: message.important ? .important : .routine)
            return event.valid ? event : nil
        }
    }
    package static func calendar(_ page: CalendarReadPage, scope: ObservationScope,
                                 identity: (CalendarReadRow) -> ObservationIdentity?) -> [ObservationEvent] {
        guard scope.source == .calendar else { return [] }
        return page.rows.prefix(200).filter { !$0.allDay }.compactMap { row in
            guard let key = identity(row) else { return nil }
            let event = ObservationEvent(id: key.eventID, scope: scope, subject: key.subjectID, kind: .appointment,
                observedAt: key.observedAt, startsAt: row.start, endsAt: row.end)
            return event.valid ? event : nil
        }
    }
}
