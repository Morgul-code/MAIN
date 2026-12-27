import Foundation
import MainDomain
import CryptoKit

/// No provider links. Only the Workspace owner-facing host can create this
/// profile-bound instance. Raw record IDs and text never enter the journal.
package struct LocalObservationHost: Sendable {
    package let scope: ObservationScope
    package let service: ObservationService
    private let identityKey: Data
    package static let kinds: Set<ObservationKind> = [.taskChanged, .appointment]

    package init(directory: URL, keys: ProfileKeys) throws {
        let key = keys.scoped("observation.local.identity.v1")
        identityKey = key
        scope = .init(source: .localTasks, id: Self.opaque("scope", key: key))
        service = try ObservationService(storage: EncryptedObservationStorage(directory: directory, keys: keys))
    }

    private static func opaque(_ value: String, key: Data) -> UUID {
        let b = Array(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key)).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// The caller must pass the current policy-filtered, confirmed rows only.
    /// No text, category, actual record id, source URI, or arbitrary context.
    package func project(_ rows: [Record], now: Date) throws -> [ObservationEvent] {
        var events: [ObservationEvent] = []
        for record in rows {
            guard let task = record.current, task.isTask, task.active else { continue }
            let subject = Self.opaque("subject/" + record.id.uuidString, key: identityKey)
            func id(_ kind: ObservationKind) -> UUID {
                // An unchanged task deserves a new attention signal when a
                // deadline enters the deterministic 24-hour/overdue band.
                let band: String
                if kind == .taskChanged, let due = task.due {
                    let distance = due.timeIntervalSince(now)
                    band = distance <= 0 ? "/overdue" : distance <= 86_400 ? "/near" : ""
                } else { band = "" }
                return Self.opaque("event/" + record.id.uuidString + "/" + String(record.revision) +
                    "/" + kind.rawValue + band, key: identityKey)
            }
            guard record.updated <= now else { throw ObservationIssue.invalid }
            let event = ObservationEvent(id: id(.taskChanged), scope: scope, subject: subject,
                kind: .taskChanged, observedAt: record.updated,
                priority: task.priority == .high ? .important : .routine, dueAt: task.due)
            guard event.valid else { throw ObservationIssue.invalid }
            events.append(event)
            if let booking = task.booking, let start = booking.start, let end = booking.end {
                let interval = ObservationEvent(id: id(.appointment), scope: scope, subject: subject,
                    kind: .appointment, observedAt: record.updated,
                    startsAt: start.addingTimeInterval(-Double(booking.travel) * 60),
                    endsAt: end.addingTimeInterval(Double(booking.travelBack) * 60))
                guard interval.valid else { throw ObservationIssue.invalid }
                events.append(interval)
            }
            guard events.count <= 1024 else { throw ObservationIssue.capacity }
        }
        return events
    }
}

package struct LocalObservationPage: Sendable {
    package let status: ObservationSourceStatus
    package let entries: [ObservationJournalEntry]
    package let attention: AttentionAssessment
    package let profile: UUID
    let generation: Int

    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}


package enum ObservationCacheSource: String, CaseIterable, Hashable, Sendable {
    case gmail, calendar
    package var source: ObservationSource {
        switch self { case .gmail: .gmail; case .calendar: .calendar }
    }
    package var readSource: AgentServiceSource {
        switch self { case .gmail: .gmail; case .calendar: .calendar }
    }
    package var kinds: Set<ObservationKind> {
        switch self { case .gmail: [.message]; case .calendar: [.appointment] }
    }
}
package enum ObservationCache: Sendable {
    case gmail(GmailInbox)
    case calendar(CalendarReadPage, fetched: Date)
    package var source: ObservationCacheSource {
        switch self { case .gmail: .gmail; case .calendar: .calendar }
    }
    package var fetched: Date {
        switch self { case .gmail(let page): page.fetched; case .calendar(_, let fetched): fetched }
    }
    package var partial: Bool {
        switch self { case .gmail(let page): page.hasMore || page.messages.count > 10
        case .calendar(let page, _): page.additional > 0 || page.rows.count > 20 }
    }
    package func fresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(fetched)
        return ObservationEvent.validDate(fetched) && age >= 0 && age < 300
    }
}

extension LocalObservationHost {
    package func cacheScope(_ source: ObservationCacheSource, binding: String) -> ObservationScope {
        .init(source: source.source, id: Self.opaque("cache/" + source.rawValue + "/" + binding, key: identityKey))
    }

    /// The cache is obtained in its existing authorized UI. No read is issued.
    /// Use the profile HMAC over the binding and provider identity, plus fixed
    /// metadata version values. Neither provider ID nor text leaves this stack.
    package func projectCache(_ cache: ObservationCache, binding: String, now: Date) throws -> [ObservationEvent] {
        guard cache.fresh(now: now) else { throw ObservationIssue.denied }
        let scope = cacheScope(cache.source, binding: binding)
        func identity(_ raw: String, version: String) -> ObservationIdentity {
            let subject = Self.opaque("cache-subject/" + scope.id.uuidString + "/" + raw, key: identityKey)
            let event = Self.opaque("cache-event/" + subject.uuidString + "/" + version, key: identityKey)
            return .init(eventID: event, subjectID: subject, observedAt: cache.fetched)
        }
        let projected: [ObservationEvent]
        switch cache {
        case .gmail(let inbox):
            let bounded = GmailInbox(messages: Array(inbox.messages.prefix(10)), hasMore: inbox.hasMore || inbox.messages.count > 10, fetched: inbox.fetched)
            projected = ObservationProjection.gmail(bounded, scope: scope) { header in
                guard !header.id.isEmpty, header.id.utf8.count <= 4096 else { return nil }
                return identity(header.id, version: header.important ? "important-unread" : "unread")
            }
        case .calendar(let page, _):
            let bounded = CalendarReadPage(window: page.window, rows: Array(page.rows.prefix(20)), additional: page.additional + max(0, page.rows.count - 20))
            projected = ObservationProjection.calendar(bounded, scope: scope) { row in
                guard let fingerprint = row.fingerprint, fingerprint.utf8.count == 64,
                      fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
                let version = String(row.start.timeIntervalSinceReferenceDate.bitPattern) + "/" +
                    String(row.end.timeIntervalSinceReferenceDate.bitPattern)
                return identity(fingerprint, version: version)
            }
        }
        // Duplicate opaque identity in a source page is ambiguous: do not
        // silently replace the prior snapshot.
        guard Set(projected.map(\.id)).count == projected.count,
              Set(projected.map(\.subject)).count == projected.count else { throw ObservationIssue.duplicateConflict }
        return projected
    }
}

package struct ObservationCachePage: Sendable {
    package let source: ObservationCacheSource
    package let status: ObservationSourceStatus
    package let entries: [ObservationJournalEntry]
    package let attention: AttentionAssessment
    package let partial: Bool
    package let cacheFresh: Bool
    package let profile: UUID
    let generation: Int
    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}
package struct ObservationCacheOverview: Sendable {
    package let source: ObservationCacheSource
    package let enabled: Bool
    package let readPermissionExists: Bool
    package let lastReviewedSnapshot: Date?
}


extension LocalObservationHost {
    package static let githubKinds: Set<ObservationKind> = [.githubRepository, .githubIssue, .githubPullRequest]
    package func githubScope(_ snapshot: GitHubPublicSnapshot) -> ObservationScope {
        .init(source: .github, id: Self.opaque("github/public/" + String(snapshot.repositoryID) +
            "/" + snapshot.repository.fullName, key: identityKey))
    }

    /// Public inspector cache only, never raw titles, body, branch, owner or
    /// API identities. The keyed subject and version are profile scoped.
    package func projectGitHub(_ snapshot: GitHubPublicSnapshot, now: Date) throws -> [ObservationEvent] {
        guard snapshot.fresh(now: now), snapshot.rows.count <= 40 else { throw ObservationIssue.denied }
        let scope = githubScope(snapshot)
        func version(_ date: Date?) -> String { date.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "none" }
        func metadata(_ subjectKey: String, _ revision: String, kind: ObservationKind,
                      priority: ObservationPriority = .routine) -> ObservationEvent {
            let subject = Self.opaque("github-subject/" + scope.id.uuidString + "/" + subjectKey, key: identityKey)
            let id = Self.opaque("github-event/" + subject.uuidString + "/" + revision, key: identityKey)
            return .init(id: id, scope: scope, subject: subject, kind: kind,
                         observedAt: snapshot.fetched, priority: priority)
        }
        let repository = metadata("repo", version(snapshot.updatedAt) + "/" + version(snapshot.pushedAt) +
            "/" + String(snapshot.archived) + "/" + String(snapshot.openIssueAndPRCount), kind: .githubRepository)
        var events = [repository]
        events += snapshot.rows.map { row in
            metadata(row.id, version(row.updatedAt) + "/" + row.state.rawValue + "/" + String(row.draft ?? false),
                kind: row.kind == .issue ? .githubIssue : .githubPullRequest,
                priority: row.kind == .pullRequest && row.state == .open && row.draft != true ? .important : .routine)
        }
        guard events.allSatisfy(\.valid), Set(events.map(\.id)).count == events.count,
              Set(events.map(\.subject)).count == events.count else { throw ObservationIssue.duplicateConflict }
        return events
    }
}

package struct GitHubObservationPage: Sendable {
    package let status: ObservationSourceStatus
    package let entries: [ObservationJournalEntry]
    package let attention: AttentionAssessment
    package let profile: UUID
    let generation: Int
    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}
