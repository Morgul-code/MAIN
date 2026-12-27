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
        service = try ObservationService(storage: EncryptedObservationStorage(directory: directory, keys: keys, requiresProfileRevision: true))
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
    let grant: ObservationGrant?
    package let status: ObservationSourceStatus
    package let entries: [ObservationJournalEntry]
    package let attention: AttentionAssessment
    package let profile: UUID
    let generation: Int

    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}


package enum ObservationCacheSource: String, CaseIterable, Hashable, Sendable {
    case gmail, calendar, todoist
    package var source: ObservationSource {
        switch self { case .gmail: .gmail; case .calendar: .calendar; case .todoist: .todoist }
    }
    package var readSource: AgentServiceSource {
        switch self { case .gmail: .gmail; case .calendar: .calendar; case .todoist: .todoist }
    }
    package var kinds: Set<ObservationKind> {
        switch self { case .gmail: [.message]; case .calendar: [.appointment]; case .todoist: [.taskChanged] }
    }
}
package enum ObservationCache: Sendable {
    case gmail(GmailInbox)
    case calendar(CalendarReadPage, fetched: Date)
    case todoist(TodoistSnapshot)
    package var source: ObservationCacheSource {
        switch self { case .gmail: .gmail; case .calendar: .calendar; case .todoist: .todoist }
    }
    package var fetched: Date {
        switch self { case .gmail(let page): page.fetched; case .calendar(_, let fetched): fetched; case .todoist(let snapshot): snapshot.fetched }
    }
    package var partial: Bool {
        switch self { case .gmail(let page): page.hasMore || page.messages.count > 10
        case .calendar(let page, _): page.additional > 0 || page.rows.count > 20
        case .todoist(let snapshot): snapshot.tasks.count > 20 }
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
        case .todoist(let snapshot):
            // Existing agent read scope limits the local result to 20 rows
            // from the explicitly fetched today/overdue list.
            let limited = TodoistSnapshot(tasks: Array(snapshot.tasks.prefix(20)), fetched: snapshot.fetched)
            projected = ObservationProjection.todoist(limited, scope: scope) { task in
                guard !task.id.isEmpty, task.id.utf8.count <= 100,
                      task.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                          (97...122).contains($0) || [45, 95].contains($0) }) else { return nil }
                let due = task.deadlineAt ?? task.dueAt
                let time = due.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "unknown"
                let band = LocalDomainObservationRules.deadlineBand(due, now: now)
                return identity(task.id, version: (task.priority >= 3 ? "important" : "routine") +
                    "/" + time + "/" + band.rawValue)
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
    let grant: ObservationGrant?
    package var grantGeneration: UUID? { grant?.generation }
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
    let grant: ObservationGrant?
    package let status: ObservationSourceStatus
    package let entries: [ObservationJournalEntry]
    package let attention: AttentionAssessment
    package let profile: UUID
    let generation: Int
    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}

package enum DomainObservationSource: String, CaseIterable, Hashable, Sendable {
    case university, training, goals
    package var source: ObservationSource {
        switch self { case .university: .university; case .training: .training; case .goals: .goals }
    }
    package var kinds: Set<ObservationKind> {
        switch self {
        case .university: [.courseChanged, .courseThresholdRisk, .courseDeadline]
        case .training: [.trainingRecorded, .trainingDiaryGap]
        case .goals: [.goalChanged, .goalReview, .goalStepDeadline]
        }
    }
    package var categories: Set<MemoryCategory> {
        switch self {
        case .university: [.education]
        case .training: [.sport]
        // Exclude personal/reflection/financial/sensitive-category goals;
        // the owner can still inspect those separately in the Goals editor.
        case .goals: [.education, .career, .projects, .sport, .routine]
        }
    }
}

package struct DomainObservationPage: Sendable {
    let grant: ObservationGrant?
    package let source: DomainObservationSource
    package let status: ObservationSourceStatus
    package let allowed: Bool
    /// nil before opt-in. false means a source snapshot is unavailable,
    /// not absence of coursework, workout or goals in the real world.
    package let dataAvailable: Bool?
    package let entries: [ObservationJournalEntry]
    package let attention: AttentionAssessment
    package let profile: UUID
    let generation: Int
    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}

extension LocalObservationHost {
    package func domainScope(_ source: DomainObservationSource) -> ObservationScope {
        .init(source: source.source, id: Self.opaque("domain/" + source.rawValue, key: identityKey))
    }

    /// The Workspace supplies only confirmed, policy-filtered current module
    /// rows. Never project raw titles, grades, health metrics, notes or content.
    package func projectDomain(_ source: DomainObservationSource, records: [Record],
                               goals: [GoalReview.Goal] = [], now: Date) throws -> [ObservationEvent] {
        guard records.count <= 1024, goals.count <= 1024 else { throw ObservationIssue.capacity }
        let scope = domainScope(source)
        func dateKey(_ date: Date) -> String { String(date.timeIntervalSinceReferenceDate.bitPattern) }
        func metadata(_ record: Record, _ kind: ObservationKind, suffix: String = "",
                      due: Date? = nil, priority: ObservationPriority = .routine,
                      goal: Bool = false, observedAt: Date? = nil) -> ObservationEvent {
            let subject = Self.opaque("domain-subject/" + scope.id.uuidString + "/" + record.id.uuidString, key: identityKey)
            let band = LocalDomainObservationRules.deadlineBand(due, now: now)
            let id = Self.opaque("domain-event/" + subject.uuidString + "/" + kind.rawValue + "/" +
                String(record.revision) + "/" + band.rawValue + "/" + suffix, key: identityKey)
            return .init(id: id, scope: scope, subject: subject, kind: kind, observedAt: observedAt ?? record.updated,
                         priority: priority, dueAt: due, relatedGoal: goal)
        }
        let rows = records.filter { row in
            guard let d = row.current, source.categories.contains(d.category), d.active,
                  d.observed <= now, row.updated <= now else { return false }
            return true
        }
        var events: [ObservationEvent] = []
        switch source {
        case .university:
            for row in rows {
                guard let draft = row.current, draft.kind == .course, let course = draft.course else { continue }
                events.append(metadata(row, .courseChanged))
                if let deadline = course.deadline { events.append(metadata(row, .courseDeadline, due: deadline)) }
                // A risk exists only if the existing validated grade formula
                // has a complete numeric grade, rounding and known threshold.
                // This is a local calculation, not an official university grade.
                let result = course.result
                if result.grade != nil, result.risk == true {
                    events.append(metadata(row, .courseThresholdRisk, priority: .important))
                }
            }
        case .training:
            let workouts = rows.filter { $0.current?.kind == .workout && $0.current?.training != nil }
            for row in workouts { events.append(metadata(row, .trainingRecorded)) }
            // Only a known last dated diary entry supports a diary gap. No
            // claim is made about actual activity or the owner's health.
            if let last = workouts.max(by: {
                let a = $0.current?.observed ?? .distantPast, b = $1.current?.observed ?? .distantPast
                return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
            }), let observed = last.current?.observed,
                LocalDomainObservationRules.recordedDiaryGap(lastRecorded: observed, now: now) {
                events.append(metadata(last, .trainingDiaryGap, suffix: dateKey(observed), priority: .important))
            }
        case .goals:
            // Use existing GoalReview policy: current related revision only,
            // same category/sensitivity, explicit task permission and no
            // stale or unauthorized linked steps. Expired goal review remains
            // a valid signal even when the linked steps are unavailable.
            for item in goals {
                let row = item.record
                guard let draft = row.current, draft.kind == .goal, source.categories.contains(draft.category),
                      draft.observed <= now, row.updated <= now else { continue }
                guard item.steps.count <= 1024, item.steps.allSatisfy({ $0.record.updated <= now }) else { throw ObservationIssue.capacity }
                let revision = item.stepsAvailable ? item.steps.map {
                    $0.record.id.uuidString + "/" + String($0.record.revision)
                }.sorted().joined(separator: "/") : ""
                let changedAt = max(row.updated, item.steps.map { $0.record.updated }.max() ?? row.updated)
                events.append(metadata(row, .goalChanged, suffix: revision, goal: true, observedAt: changedAt))
                if let review = draft.review { events.append(metadata(row, .goalReview, due: review, goal: true)) }
                // Earliest explicitly dated, outstanding current-version step;
                // never infer lack of progress from absent/inaccessible steps.
                if item.stepsAvailable, let nearest = item.steps.filter({ !$0.done && $0.due != nil })
                    .min(by: { ($0.due ?? .distantFuture, $0.id.uuidString) < ($1.due ?? .distantFuture, $1.id.uuidString) }),
                    let due = nearest.due {
                    events.append(metadata(row, .goalStepDeadline, suffix: nearest.id.uuidString + "/" +
                        String(nearest.record.revision) + "/" + dateKey(due), due: due, goal: true, observedAt: max(row.updated, nearest.record.updated)))
                }
            }
        }
        guard events.count <= 1024, events.allSatisfy(\.valid),
              Set(events.map(\.id)).count == events.count else { throw ObservationIssue.capacity }
        return events
    }
}

extension LocalObservationHost {
    package var manualActivityScope: ObservationScope {
        .init(source: .macActivity, id: Self.opaque("manual-activity/owner-selected/v1", key: identityKey))
    }

    package func manualActivityEvent(_ digest: WorkActivityDigest, session: UUID, capturedAt: Date) throws -> ObservationEvent {
        guard digest.valid, ObservationEvent.validDate(capturedAt) else { throw ObservationIssue.invalid }
        let scope = manualActivityScope
        let subject = Self.opaque("manual-activity-subject/" + session.uuidString, key: identityKey)
        let eventID = Self.opaque("manual-activity-digest/" + session.uuidString, key: identityKey)
        return .init(id: eventID, scope: scope, subject: subject, kind: .activity,
                     observedAt: capturedAt, activityDigest: digest)
    }
}

package struct SavedManualActivityDigest: Equatable, Sendable {
    package let digest: WorkActivityDigest
    package let capturedAt: Date
}

extension SavedDialogue {
    /// Existing admission excludes private/reviewed-context turns. Exclude
    /// entire mixed receipt/attachment archives, never read their text.
    var dialogueObservationMetadata: DialogueArchiveMetadata {
        .init(archiveID: id, saved: saved, localRoute: mode == Mode.local.rawValue,
            hasAudience: audience != nil, containsDisplayOnlyOrAttachments: messages.contains {
                $0.localOnly == true || $0.files?.isEmpty == false
            }, pairIDs: messages.map(\.id))
    }
}
extension LocalObservationHost {
    package var dialogueScope: ObservationScope {
        .init(source: .dialogue, id: Self.opaque("local-ordinary-archive/v1", key: identityKey))
    }
    package func projectDialogue(_ descriptors: [DialogueArchiveMetadata], now: Date) throws -> [ObservationEvent] {
        let scope = dialogueScope
        let rows = try DialogueObservationPolicy.eligible(descriptors, now: now)
        return rows.map { row in
            let subject = Self.opaque("dialogue-subject/" + scope.id.uuidString + "/" + row.archiveID.uuidString, key: identityKey)
            let version = String(row.saved.timeIntervalSinceReferenceDate.bitPattern) + "/" +
                row.pairIDs.map(\.uuidString).joined(separator: "/")
            let event = Self.opaque("dialogue-event/" + subject.uuidString + "/" + version, key: identityKey)
            return .init(id: event, scope: scope, subject: subject, kind: .dialogue, observedAt: row.saved)
        }
    }
}
package struct DialogueObservationPage: Sendable {
    let grant: ObservationGrant?
    package let status: ObservationSourceStatus
    package let allowed: Bool
    package let entries: [ObservationJournalEntry]
    package let profile: UUID
    let generation: Int
    let archiveEpoch: UUID
    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}

extension LocalObservationHost {
    package func manualImportScope(_ source: ManualObservationSource) -> ObservationScope {
        .init(source: source.source, id: Self.opaque("manual-import/" + source.rawValue + "/v1", key: identityKey))
    }

    package func projectManualImport(_ preview: ManualObservationImport, now: Date) throws -> [ObservationEvent] {
        let scope = manualImportScope(preview.source)
        func stamp(_ value: Date?) -> String {
            value.map { String(Int64($0.timeIntervalSince1970)) } ?? "-"
        }
        return try preview.rows.map { row in
            guard row.observedAt <= now, now.timeIntervalSince(row.observedAt) <= 30 * 86_400 else {
                throw ObservationIssue.invalid
            }
            // Equal source+kind+timestamp combinations represent one metadata
            // signal, not a count of individual underlying transactions.
            let prefix = "manual-import/" + preview.source.rawValue + "/" + row.kind.rawValue
            let key = [prefix, stamp(row.dueAt), stamp(row.startsAt), stamp(row.endsAt)].joined(separator: "/")
            let subject = Self.opaque(key, key: identityKey)
            let id = Self.opaque(key + "/" + stamp(row.observedAt), key: identityKey)
            let event = ObservationEvent(id: id, scope: scope, subject: subject, kind: row.kind,
                observedAt: row.observedAt, dueAt: row.dueAt, startsAt: row.startsAt, endsAt: row.endsAt)
            guard event.valid else { throw ObservationIssue.invalid }
            return event
        }
    }
}
