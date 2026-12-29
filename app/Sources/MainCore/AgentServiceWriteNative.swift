import Foundation
import EventKit

/// The concrete service gateway owns the real credential. The view and
/// preview receive only the opaque binding and verified, selected rows.
package struct AgentTodoistWriteCandidates: Sendable {
    package let binding: String
    package let tasks: [TodoistTask]
}

@MainActor package enum AgentServiceTodoistWrites {
    package static func binding(_ kind: AgentServiceWriteKind, namespace: ProfileNamespace) throws -> String {
        guard kind == .todoistCreate || kind == .todoistComplete else { throw AgentServiceWriteIssue.invalid }
        let vault = TodoistKeychain(namespace: namespace)
        if kind == .todoistCreate, try !vault.taskCreationAllowed() { throw TodoistWriteIssue.optIn }
        guard let token = try vault.load(), let binding = AgentServiceBinding.todoist(token, profile: namespace.scope)
        else { throw AgentServiceWriteIssue.disconnected }
        return binding
    }

    /// User-triggered candidate list only. No model-selected ID or arbitrary
    /// search query. The existing Today/Overdue connector provides real rows.
    package static func candidates(namespace: ProfileNamespace, permitted: @escaping @MainActor () -> Bool) async throws -> AgentTodoistWriteCandidates {
        try Task.checkCancellation()
        guard permitted() else { throw AgentServiceWriteIssue.disabled }
        let vault = TodoistKeychain(namespace: namespace)
        guard let token = try vault.load(), let binding = AgentServiceBinding.todoist(token, profile: namespace.scope) else {
            throw AgentServiceWriteIssue.disconnected
        }
        let snapshot = try await TodoistReader().todayAndOverdue(token: token)
        try Task.checkCancellation()
        guard permitted(), try vault.load() == token else { throw AgentServiceWriteIssue.changed }
        return .init(binding: binding, tasks: snapshot.tasks.filter { !$0.recurring })
    }

    package static func inspect(_ candidate: TodoistTask, list: AgentTodoistWriteCandidates,
                                namespace: ProfileNamespace, permitted: @escaping @MainActor () -> Bool) async throws -> AgentTodoistCompletionTarget {
        try Task.checkCancellation()
        guard permitted(), list.tasks.contains(candidate), !candidate.recurring else { throw AgentServiceWriteIssue.changed }
        let vault = TodoistKeychain(namespace: namespace)
        guard let token = try vault.load(), AgentServiceBinding.todoist(token, profile: namespace.scope) == list.binding
        else { throw AgentServiceWriteIssue.changed }
        let target = try await AgentTodoistCloser().inspect(candidate, token: token)
        try Task.checkCancellation()
        guard permitted(), try vault.load() == token else { throw AgentServiceWriteIssue.changed }
        return target
    }

    package static func execute(_ ticket: AgentServiceWriteTicket, namespace: ProfileNamespace,
                                permitted: @escaping @MainActor () -> Bool) async -> AgentServiceWriteReceipt {
        let preview = ticket.preview
        guard ticket.claim(), permitted(), Date.now < preview.expires, !Task.isCancelled else {
            return .init(preview: preview, status: .notSent, message: AgentServiceWriteIssue.changed.errorDescription!)
        }
        let vault = TodoistKeychain(namespace: namespace)
        let lock = AgentWriteKeychain(namespace: namespace)
        switch preview.payload {
        case .todoistCreate:
            return await AgentTodoistCreateGateway.perform(preview, vault: vault, writer: TodoistTaskWriter()) { token in
                guard permitted(), Date.now < preview.expires, AgentServiceBinding.todoist(token, profile: namespace.scope) == preview.binding,
                      (try? vault.load()) == token, (try? vault.taskCreationAllowed()) == true else { return false }
                return true
            }
        case .todoistComplete:
            let token: String
            do {
                guard permitted(), let current = try vault.load(),
                      AgentServiceBinding.todoist(current, profile: namespace.scope) == preview.binding
                else { throw AgentServiceWriteIssue.changed }
                token = current
            } catch {
                return .init(preview: preview, status: .notSent, message: AgentServiceWriteIssue.changed.errorDescription!)
            }
            return await AgentTodoistCloseGateway.perform(preview, token: token, lock: lock, writer: AgentTodoistCloser()) {
                permitted() && Date.now < preview.expires && (try? vault.load()) == token &&
                    AgentServiceBinding.todoist(token, profile: namespace.scope) == preview.binding
            }
        case .calendarCreate:
            return .init(preview: preview, status: .notSent, message: AgentServiceWriteIssue.invalid.errorDescription!)
        }
    }

    package static func pending(_ kind: AgentServiceWriteKind, namespace: ProfileNamespace) throws -> Bool {
        if kind == .todoistCreate { return try TodoistKeychain(namespace: namespace).hasPendingTaskCreation(mode: .silent) }
        return try AgentWriteKeychain(namespace: namespace).hasPending(kind)
    }

    /// Only call after a separate owner check of the actual Todoist history
    /// or Calendar. For create, the original settings UI also offers this.
    package static func resolvePending(_ kind: AgentServiceWriteKind, namespace: ProfileNamespace) throws {
        if kind == .todoistCreate { try TodoistKeychain(namespace: namespace).resolvePendingTaskCreation() }
        else { try AgentWriteKeychain(namespace: namespace).resolve(kind) }
    }
}

/// No EventKit access prompt. Only previously selected writable calendars,
/// with exact target/source identity and selected-set binding.
@MainActor package enum AgentServiceCalendarWrites {
    package static func binding(selection: [String]?, namespace: ProfileNamespace) throws -> String {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let selection, let value = AgentServiceBinding.calendar(selection, profile: namespace.scope) else {
            throw AgentServiceWriteIssue.disconnected
        }
        return value
    }

    package static func targets(selection: [String]?, namespace: ProfileNamespace) throws -> [AgentCalendarWriteTarget] {
        _ = try binding(selection: selection, namespace: namespace)
        guard let selection else { throw AgentServiceWriteIssue.disconnected }
        let store = EKEventStore()
        let rows = store.calendars(for: .event).filter { selection.contains($0.calendarIdentifier) }
        guard Set(rows.map(\.calendarIdentifier)) == Set(selection) else { throw AgentServiceWriteIssue.changed }
        return rows.filter(\.allowsContentModifications).compactMap { target($0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    fileprivate static func target(_ calendar: EKCalendar) -> AgentCalendarWriteTarget? {
        guard let source = calendar.source else { return nil }
        let value = AgentCalendarWriteTarget(calendarID: calendar.calendarIdentifier, sourceID: source.sourceIdentifier,
                                             title: calendar.title, sourceTitle: source.title)
        return value.valid ? value : nil
    }

    /// EventKit accepted a single local save and re-read that exact item.
    /// Google/iCloud synchronization is not asserted. An uncertain save
    /// retains the local lock and never retries.
    package static func execute(_ ticket: AgentServiceWriteTicket, namespace: ProfileNamespace,
                                selection: @escaping @MainActor () -> [String]?,
                                permitted: @escaping @MainActor () -> Bool) -> AgentServiceWriteReceipt {
        let preview = ticket.preview
        guard ticket.claim(), case .calendarCreate = preview.payload, permitted(),
              Date.now < preview.expires, let selected = selection() else {
            return .init(preview: preview, status: .notSent, message: AgentServiceWriteIssue.changed.errorDescription!)
        }
        let authorized: @MainActor () -> Bool = {
            permitted() && Date.now < preview.expires && selection() == selected &&
            (try? binding(selection: selection(), namespace: namespace)) == preview.binding
        }
        let writer = AgentEventKitWriter(selected: selected, authorized: authorized)
        return AgentCalendarWriteGateway.perform(preview, lock: AgentWriteKeychain(namespace: namespace),
                                                 writer: writer, authorized: authorized)
    }
}

/// Native adapter only, isolated from preview/mutation authority.
@MainActor private final class AgentEventKitWriter: AgentCalendarCommitter {
    private let store = EKEventStore()
    private let selected: Set<String>
    private let authorized: @MainActor () -> Bool
    init(selected: [String], authorized: @escaping @MainActor () -> Bool) {
        self.selected = Set(selected); self.authorized = authorized
    }

    private func calendar(_ id: String) -> EKCalendar? {
        guard authorized(), !Task.isCancelled, selected.contains(id),
              let calendar = store.calendar(withIdentifier: id), calendar.allowsContentModifications else { return nil }
        let available = Set(store.calendars(for: .event).filter { selected.contains($0.calendarIdentifier) }.map(\.calendarIdentifier))
        return available == selected ? calendar : nil
    }

    func resolve(_ expected: AgentCalendarWriteTarget) -> AgentCalendarWriteTarget? {
        calendar(expected.calendarID).flatMap { AgentServiceCalendarWrites.target($0) }
    }

    func duplicate(_ draft: CalendarCreateDraft) throws -> Bool {
        guard let calendar = calendar(draft.calendarID) else { throw AgentServiceWriteIssue.changed }
        let predicate = store.predicateForEvents(withStart: draft.start, end: draft.end, calendars: [calendar])
        return store.events(matching: predicate).contains {
            $0.status != .canceled && $0.calendar?.calendarIdentifier == draft.calendarID &&
                $0.title == draft.title && $0.startDate == draft.start && $0.endDate == draft.end
        }
    }

    func commit(_ draft: CalendarCreateDraft, expected: AgentCalendarWriteTarget) -> AgentCalendarCommitResult {
        guard let calendar = calendar(draft.calendarID), AgentServiceCalendarWrites.target(calendar) == expected,
              CalendarCreateDraft(calendarID: draft.calendarID, title: draft.title, start: draft.start, end: draft.end, now: .now) == draft,
              !Attachment.suspect(draft.title), (try? duplicate(draft)) == false,
              authorized(), !Task.isCancelled else { return .notSent }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar; event.title = draft.title; event.startDate = draft.start; event.endDate = draft.end
        event.isAllDay = false
        // Single event only; no invites, recurrence, notes, location, URLs
        // or explicit reminders. Calendar sync itself is external.
        event.alarms = nil; event.recurrenceRules = nil
        do { try store.save(event, span: .thisEvent, commit: true) }
        catch { return .uncertain }
        guard let id = event.eventIdentifier, !id.isEmpty,
              let item = store.event(withIdentifier: id), item.calendar?.calendarIdentifier == expected.calendarID,
              item.title == draft.title, item.startDate == draft.start, item.endDate == draft.end, !item.isAllDay
        else { return .uncertain }
        return .verified
    }
}
