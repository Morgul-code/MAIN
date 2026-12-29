import Foundation
import EventKit
import MainCore
import MainDomain

/// Real service adapters, used only after a bound AgentServiceRead review.
/// No OAuth flow, no calendar permission prompt, and no secret in a result.
@MainActor struct AgentServiceReadAdapter {
    let main: Client
    let space: Workspace
    let agentChat: Bool
    init(main: Client, space: Workspace, agentChat: Bool = false) {
        self.main = main; self.space = space; self.agentChat = agentChat
    }
    var allowed: Bool {
        guard main.workspace === space, !main.inLab, !main.confidential, main.mode != .demo,
              !space.networked, !space.busy, space.approval == nil else { return false }
        if !agentChat { return !main.locked }
        // The current agent job owns its own lock, not other commands' locks.
        return main.agentChatTask != nil && !main.busy && !main.chat.streaming &&
            !main.plan.busy && main.importing == nil && main.calendarChatDraft == nil &&
            main.geminiApproval == nil && !main.voice.capturing
    }

    /// Observe the real, selected connection without a network request.
    /// The caller invokes this only while granting or starting a user read.
    func binding(_ source: AgentServiceSource) throws -> String {
        guard allowed else { throw AgentServiceReadIssue.disabled }
        let profile = main.profileNamespace.scope
        let value: String?
        switch source {
        case .gmail:
            let session = main.gmailSession
            guard !session.needsReauth else { throw GmailIssue.expired }
            let credential: GmailCredential
            if let current = session.credential { credential = current }
            else {
                guard let saved = try GmailKeychain(namespace: main.profileNamespace).load(mode: agentChat ? .silent : .interactive) else { throw AgentServiceReadIssue.disconnected }
                credential = saved
            }
            value = AgentServiceBinding.gmail(credential, profile: profile)
        case .todoist:
            guard let token = try TodoistKeychain(namespace: main.profileNamespace).load(mode: agentChat ? .silent : .interactive) else { throw AgentServiceReadIssue.disconnected }
            value = AgentServiceBinding.todoist(token, profile: profile)
        case .calendar:
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
                  let selected = space.calendarSelection else { throw AgentServiceReadIssue.disconnected }
            value = AgentServiceBinding.calendar(selected, profile: profile)
        }
        guard let value else { throw AgentServiceReadIssue.disconnected }
        return value
    }

    func read(_ source: AgentServiceSource, binding: String, calendarDays: Int = 8) async throws -> AgentServiceReadResult {
        try Task.checkCancellation()
        guard allowed else { throw AgentServiceReadIssue.disabled }
        let result: AgentServiceReadResult
        switch source {
        case .gmail: result = try await gmail(binding)
        case .todoist: result = try await todoist(binding)
        case .calendar: result = try calendar(binding, days: calendarDays)
        }
        try Task.checkCancellation()
        guard allowed else { throw AgentServiceReadIssue.changed }
        return result
    }

    private func gmail(_ binding: String) async throws -> AgentServiceReadResult {
        let session = main.gmailSession
        let vault = GmailKeychain(namespace: main.profileNamespace)
        guard !session.needsReauth else { throw GmailIssue.expired }
        if session.credential == nil {
            // Access the saved credential only in a user-confirmed read,
            // never from status display or a background connection probe.
            guard let saved = try vault.load(mode: agentChat ? .silent : .interactive) else { throw AgentServiceReadIssue.disconnected }
            guard AgentServiceBinding.gmail(saved, profile: main.profileNamespace.scope) == binding else { throw AgentServiceReadIssue.changed }
            session.clearInbox()
            session.credential = saved; session.saved = true
        }
        guard let credential = session.credential else { throw AgentServiceReadIssue.disconnected }
        guard AgentServiceBinding.gmail(credential, profile: main.profileNamespace.scope) == binding else { throw AgentServiceReadIssue.changed }
        if let page = session.inbox, session.hasFreshInbox() { return .gmail(page, cached: true) }
        let previous = session.reader
        // Isolate an agent refresh from possible Gmail UI work/cancellation.
        // On success publish the complete page and its own reader together.
        let reader = GmailReader()
        var expected = credential
        do {
            let page = try await reader.inbox(credential) { current in
                try Task.checkCancellation()
                guard allowed, session.reader === previous, session.credential == expected,
                      !session.needsReauth else { throw AgentServiceReadIssue.changed }
                if session.saved { try vault.save(current) }
                session.credential = current
                expected = current
            }
            try Task.checkCancellation()
            guard allowed, session.reader === previous, session.credential == expected, !session.needsReauth else {
                throw AgentServiceReadIssue.changed
            }
            session.reader = reader
            session.inbox = page
            return .gmail(page)
        } catch {
            if !Task.isCancelled, allowed, session.reader === previous,
               let issue = error as? GmailIssue, issue == .expired || issue == .denied {
                session.clearInbox(); session.needsReauth = true
            }
            throw error
        }
    }

    private func todoist(_ binding: String) async throws -> AgentServiceReadResult {
        let vault = TodoistKeychain(namespace: main.profileNamespace)
        guard let token = try vault.load(mode: agentChat ? .silent : .interactive) else { throw AgentServiceReadIssue.disconnected }
        guard AgentServiceBinding.todoist(token, profile: main.profileNamespace.scope) == binding else { throw AgentServiceReadIssue.changed }
        let snapshot = try await TodoistReader().todayAndOverdue(token: token)
        try Task.checkCancellation()
        guard allowed else { throw AgentServiceReadIssue.changed }
        return .todoist(snapshot)
    }

    private func calendar(_ binding: String, days: Int = 8) throws -> AgentServiceReadResult {
        guard let window = CalendarReadWindow(now: .now, days: days) else { throw AgentServiceReadIssue.disconnected }
        return .calendar(.preview(try calendarRows(binding, window: window), in: window), fetched: .now)
    }

    func calendarRows(_ binding: String, window: CalendarReadWindow) throws -> [CalendarReadRow] {
        guard allowed, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let selected = space.calendarSelection, !selected.isEmpty,
              Set(selected).count == selected.count else { throw AgentServiceReadIssue.disconnected }
        guard AgentServiceBinding.calendar(selected, profile: main.profileNamespace.scope) == binding else { throw AgentServiceReadIssue.changed }
        let store = EKEventStore()
        let chosen = store.calendars(for: .event).filter { selected.contains($0.calendarIdentifier) }
        guard Set(chosen.map(\.calendarIdentifier)) == Set(selected) else { throw AgentServiceReadIssue.changed }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: chosen)
        let allowedIDs = Set(selected)
        let rows: [CalendarReadRow] = store.events(matching: predicate).compactMap { event in
            guard let id = event.calendar?.calendarIdentifier, allowedIDs.contains(id), event.status != .canceled,
                  let start = event.startDate, let end = event.endDate else { return nil }
            return .init(title: event.title, start: start, end: end, allDay: event.isAllDay)
        }
        try Task.checkCancellation()
        guard allowed, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              space.calendarSelection == selected else { throw AgentServiceReadIssue.changed }
        return rows
    }
}
