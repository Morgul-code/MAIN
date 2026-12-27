import Foundation

/// Local metadata only. Providers never receive this journal directly.
package enum ObservationSource: String, Codable, CaseIterable, Sendable {
    case localTasks, calendar, gmail, todoist, github, university, macActivity, mobile, finance, training, goals, dialogue
}
package enum ObservationKind: String, Codable, CaseIterable, Sendable {
    case deadline, taskChanged, appointment, message, problem, activity, financialChange, training, dialogue
    case githubRepository, githubIssue, githubPullRequest
    case courseChanged, courseThresholdRisk, courseDeadline, trainingRecorded, trainingDiaryGap, goalChanged, goalReview, goalStepDeadline
}
package enum ObservationPriority: Int, Codable, Sendable {
    case routine, important, urgent
}
package enum ObservationIssue: Error, Equatable, Sendable {
    case denied, invalid, staleGrant, duplicateConflict, capacity, corruptStore, storage, adapter
}

/// Opaque, profile-scoped identifiers. Source adapters must generate stable
/// opaque IDs locally; no external identifiers, titles, text, file paths or keys.
package struct ObservationScope: Codable, Hashable, Sendable {
    package let source: ObservationSource
    package let id: UUID
    package init(source: ObservationSource, id: UUID) { self.source = source; self.id = id }
}
package struct ObservationGrant: Codable, Equatable, Sendable {
    package let scope: ObservationScope
    package let allowedKinds: Set<ObservationKind>
    package let generation: UUID
    init(scope: ObservationScope, allowedKinds: Set<ObservationKind>) {
        self.scope = scope; self.allowedKinds = allowedKinds; generation = UUID()
    }
}

/// All fields are fixed typed metadata. No arbitrary payload, message body,
/// URI, user content, provider secret or model prompt is supported.
package struct ObservationEvent: Codable, Equatable, Identifiable, Sendable {
    package let schemaVersion: Int
    package let id: UUID
    package let scope: ObservationScope
    package let subject: UUID
    package let kind: ObservationKind
    package let observedAt: Date
    package let priority: ObservationPriority
    package let dueAt: Date?
    package let startsAt: Date?
    package let endsAt: Date?
    package let relatedGoal: Bool
    package let needsInterpretation: Bool
    package let activityDigest: WorkActivityDigest?
    package init(id: UUID, scope: ObservationScope, subject: UUID, kind: ObservationKind,
                 observedAt: Date, priority: ObservationPriority = .routine,
                 dueAt: Date? = nil, startsAt: Date? = nil, endsAt: Date? = nil,
                 relatedGoal: Bool = false, needsInterpretation: Bool = false,
                 activityDigest: WorkActivityDigest? = nil) {
        schemaVersion = 1; self.id = id; self.scope = scope; self.subject = subject
        self.kind = kind; self.observedAt = observedAt; self.priority = priority
        self.dueAt = dueAt; self.startsAt = startsAt; self.endsAt = endsAt
        self.relatedGoal = relatedGoal; self.needsInterpretation = needsInterpretation
        self.activityDigest = activityDigest
    }
    package var valid: Bool {
        guard schemaVersion == 1, Self.validDate(observedAt),
              [dueAt, startsAt, endsAt].compactMap({ $0 }).allSatisfy(Self.validDate),
              dueAt == nil || [.deadline, .taskChanged, .courseDeadline, .goalReview, .goalStepDeadline].contains(kind),
              (startsAt == nil) == (endsAt == nil) else { return false }
        if scope.source == .macActivity {
            guard kind == .activity, activityDigest?.valid == true, priority == .routine, dueAt == nil,
                  !relatedGoal, !needsInterpretation else { return false }
        } else if activityDigest != nil { return false }
        if kind == .appointment {
            guard let start = startsAt, let end = endsAt, end > start else { return false }
        } else if startsAt != nil { return false }
        return true
    }
    static func validDate(_ date: Date) -> Bool {
        (0...7_258_118_400).contains(date.timeIntervalSince1970)
    }
}

/// Caller must provide an atomic local, encrypted persistence implementation.
/// No plaintext file backend is provided. save() must compare the exact
/// expected prior bytes and atomically replace them, or leave them untouched.
/// Opaque exact encrypted replica revision, including an explicitly absent
/// first-run replica. This value never enters an event or persisted journal.
package struct ObservationProfileRevision: Sendable, Equatable {
    let sealed: Data?
    init(sealed: Data?) { self.sealed = sealed }
}
package protocol ObservationStorage: Sendable {
    func load() throws -> Data?
    func save(_ sealedByStorage: Data, replacing expected: Data?, profileRevision: ObservationProfileRevision?) throws
}

/// Explicit manual refresh only. This interface cannot schedule background
/// work or invoke a model. Production adapters must not log raw service data.
package protocol ObservationAdapter: Sendable {
    var scope: ObservationScope { get }
    func read(grant: ObservationGrant, now: Date) async throws -> [ObservationEvent]
}
package enum ObservationSourceHealth: String, Codable, Sendable { case disabled, idle, ready, failed }
package struct ObservationSourceStatus: Codable, Equatable, Sendable {
    package let scope: ObservationScope
    package let health: ObservationSourceHealth
    package let lastAttempt: Date?
    package let failures: Int
}
package struct ObservationReceipt: Equatable, Sendable {
    package let accepted: Int
    package let duplicates: Int
    package let pending: Int
}
package struct ObservationJournalEntry: Codable, Equatable, Sendable {
    package let event: ObservationEvent
    package fileprivate(set) var acknowledged: Bool
}
package struct ObservationJournal: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let limit: Int
    package fileprivate(set) var grants: [ObservationGrant]
    package fileprivate(set) var entries: [ObservationJournalEntry]
    package fileprivate(set) var statuses: [ObservationSourceStatus]

    init(limit: Int) {
        schemaVersion = 1; self.limit = limit; grants = []; entries = []; statuses = []
    }
    var valid: Bool {
        guard schemaVersion == 1, (2...4096).contains(limit),
              entries.count <= limit, grants.count <= 64, statuses.count <= 64,
              Set(grants.map(\.scope)).count == grants.count,
              Set(entries.map { $0.event.id }).count == entries.count,
              Set(statuses.map(\.scope)).count == statuses.count,
              grants.allSatisfy({ !$0.allowedKinds.isEmpty }),
              statuses.count == grants.count else { return false }
        for state in statuses {
            guard grants.contains(where: { $0.scope == state.scope }), state.health != .disabled,
                  (0...100).contains(state.failures),
                  state.lastAttempt.map(ObservationEvent.validDate) ?? true else { return false }
        }
        for row in entries {
            guard row.event.valid, grants.contains(where: {
                $0.scope == row.event.scope && $0.allowedKinds.contains(row.event.kind)
            }) else { return false }
        }
        return true
    }
    package var pending: [ObservationEvent] { entries.filter { !$0.acknowledged }.map(\.event) }
}

/// Serialized local journal. Each operation persists a checked candidate
/// before publishing it. A failed save never changes in-memory state.
/// No timer, external mutations, notification, or LLM execution.
package actor ObservationService {
    private let storage: any ObservationStorage
    private var journal: ObservationJournal
    private var persistedBytes: Data?
    private let limit: Int
    private var inFlight: Set<ObservationScope> = []
    package init(storage: any ObservationStorage, limit: Int = 1024) throws {
        guard (2...4096).contains(limit) else { throw ObservationIssue.invalid }
        self.storage = storage
        self.limit = limit
        let loaded: Data?
        do { loaded = try storage.load() } catch { throw ObservationIssue.storage }
        if let loaded {
            guard loaded.count <= 8_000_000,
                  let decoded = try? JSONDecoder().decode(ObservationJournal.self, from: loaded),
                  decoded.valid, decoded.limit == limit else { throw ObservationIssue.corruptStore }
            journal = decoded
        } else { journal = ObservationJournal(limit: limit) }
        persistedBytes = loaded
    }

    /// Independent app instances share the same encrypted profile. Never
    /// authorize an action or reveal cached events from a stale grant epoch.
    /// A concurrent change between this read and commit is rejected by CAS.
    private func reload() throws {
        let loaded: Data?
        do { loaded = try storage.load() } catch { throw ObservationIssue.storage }
        if loaded == persistedBytes { return }
        guard let loaded, loaded.count <= 8_000_000,
              let decoded = try? JSONDecoder().decode(ObservationJournal.self, from: loaded),
              decoded.valid, decoded.limit == limit else { throw ObservationIssue.corruptStore }
        journal = decoded
        persistedBytes = loaded
    }

    package func checkedSnapshot() throws -> ObservationJournal {
        try reload()
        return journal
    }

    // Compatibility accessor for local callers with no error presentation.
    // Suppress stale data on any storage failure; the owner dashboard uses
    // checkedSnapshot() instead to distinguish unavailable from disabled.
    package func snapshot() -> ObservationJournal {
        (try? checkedSnapshot()) ?? ObservationJournal(limit: limit)
    }

    package func status(_ scope: ObservationScope) -> ObservationSourceStatus {
        snapshot().statuses.first(where: { $0.scope == scope }) ??
            .init(scope: scope, health: .disabled, lastAttempt: nil, failures: 0)
    }

    /// Must be called by the owner-facing settings control, not a model.
    /// Regranting or revoking purges retained metadata for that scope.
    @discardableResult package func enable(scope: ObservationScope, kinds: Set<ObservationKind>, profileRevision: ObservationProfileRevision? = nil) throws -> ObservationGrant {
        try reload()
        guard !kinds.isEmpty else { throw ObservationIssue.invalid }
        var next = journal
        next.entries.removeAll { $0.event.scope == scope }
        next.grants.removeAll { $0.scope == scope }; next.statuses.removeAll { $0.scope == scope }
        guard next.grants.count < 64 else { throw ObservationIssue.capacity }
        let grant = ObservationGrant(scope: scope, allowedKinds: kinds)
        next.grants.append(grant)
        next.statuses.append(.init(scope: scope, health: .idle, lastAttempt: nil, failures: 0))
        try commit(next, profileRevision: profileRevision)
        return grant
    }
    package func disable(scope: ObservationScope, profileRevision: ObservationProfileRevision? = nil) throws {
        try reload()
        var next = journal
        next.entries.removeAll { $0.event.scope == scope }
        next.grants.removeAll { $0.scope == scope }; next.statuses.removeAll { $0.scope == scope }
        try commit(next, profileRevision: profileRevision)
    }

    /// One explicitly owner-approved connection per cache source. Replacing
    /// the binding removes its previous scope and all retained metadata.
    @discardableResult package func enableCache(scope: ObservationScope, kinds: Set<ObservationKind>, profileRevision: ObservationProfileRevision? = nil) throws -> ObservationGrant {
        try reload()
        try Task.checkCancellation()
        guard [.calendar, .gmail, .todoist, .github, .university, .training, .goals, .macActivity].contains(scope.source), !kinds.isEmpty else { throw ObservationIssue.invalid }
        if let current = journal.grants.first(where: { $0.scope == scope && $0.allowedKinds == kinds }) { return current }
        var next = journal
        next.entries.removeAll { $0.event.scope.source == scope.source }
        next.grants.removeAll { $0.scope.source == scope.source }
        next.statuses.removeAll { $0.scope.source == scope.source }
        guard next.grants.count < 64 else { throw ObservationIssue.capacity }
        let grant = ObservationGrant(scope: scope, allowedKinds: kinds)
        next.grants.append(grant)
        next.statuses.append(.init(scope: scope, health: .idle, lastAttempt: nil, failures: 0))
        try Task.checkCancellation()
        try commit(next, profileRevision: profileRevision)
        return grant
    }
    package func disableCache(source: ObservationSource, profileRevision: ObservationProfileRevision? = nil) throws {
        try reload()
        guard [.calendar, .gmail, .todoist, .github, .university, .training, .goals, .macActivity].contains(source) else { throw ObservationIssue.invalid }
        var next = journal
        next.entries.removeAll { $0.event.scope.source == source }
        next.grants.removeAll { $0.scope.source == source }
        next.statuses.removeAll { $0.scope.source == source }
        try commit(next, profileRevision: profileRevision)
    }

    package func pending() -> [ObservationEvent] { snapshot().pending }

    /// Acknowledge only after deterministic processing has completed. Pending
    /// events survive restart. ACK is idempotent while entry retained.
    package func acknowledge(_ ids: Set<UUID>, grant: ObservationGrant, profileRevision: ObservationProfileRevision? = nil) throws {
        try reload()
        try Task.checkCancellation()
        // An old UI page cannot hide newly observed events after an explicit
        // revoke/regrant: stable event IDs can survive the permission epoch.
        guard journal.grants.contains(grant) else { throw ObservationIssue.staleGrant }
        let allowedIDs = Set(journal.entries.filter {
            $0.event.scope == grant.scope && grant.allowedKinds.contains($0.event.kind)
        }.map { $0.event.id })
        guard ids.isSubset(of: allowedIDs) else { throw ObservationIssue.invalid }
        var next = journal
        for index in next.entries.indices where ids.contains(next.entries[index].event.id) {
            next.entries[index].acknowledged = true
        }
        try Task.checkCancellation()
        try commit(next, profileRevision: profileRevision)
    }

    /// A trusted adapter may supply a batch already obtained through an
    /// explicit permitted service read. No missing row implies completion.
    package func ingest(_ events: [ObservationEvent], grant: ObservationGrant, now: Date, profileRevision: ObservationProfileRevision? = nil) throws -> ObservationReceipt {
        try reload()
        try Task.checkCancellation()
        guard journal.grants.contains(grant) else { throw ObservationIssue.staleGrant }
        guard ObservationEvent.validDate(now), events.count <= journal.limit else { throw ObservationIssue.invalid }
        var next = journal
        var accepted = 0, duplicates = 0
        for event in events {
            guard event.valid, event.scope == grant.scope, grant.allowedKinds.contains(event.kind),
                  event.observedAt <= now else { throw ObservationIssue.invalid }
            if let prior = next.entries.first(where: { $0.event.id == event.id }) {
                guard prior.event == event else { throw ObservationIssue.duplicateConflict }
                duplicates += 1
            } else {
                next.entries.append(.init(event: event, acknowledged: false))
                accepted += 1
            }
        }
        // Never evict unprocessed events. Deduplication horizon is explicit:
        // IDs remain known while their acknowledged entries are retained.
        while next.entries.count > next.limit {
            guard let index = next.entries.firstIndex(where: { $0.acknowledged }) else { throw ObservationIssue.capacity }
            next.entries.remove(at: index)
        }
        setStatus(&next, grant.scope, .ready, now, 0)
        try Task.checkCancellation()
        try commit(next, profileRevision: profileRevision)
        return .init(accepted: accepted, duplicates: duplicates, pending: next.pending.count)
    }

    /// Authoritative local task snapshot only. Removed, completed or no-longer
    /// permitted records must not keep producing overdue signals. Preserve ACK
    /// for unchanged current revisions; changed revisions become new pending
    /// events. The history is intentionally not kept for this scope.
    package func replaceLocalTasks(_ events: [ObservationEvent], grant: ObservationGrant, now: Date, profileRevision: ObservationProfileRevision? = nil) throws -> ObservationReceipt {
        try reload()
        try Task.checkCancellation()
        guard grant.scope.source == .localTasks, journal.grants.contains(grant) else { throw ObservationIssue.staleGrant }
        guard ObservationEvent.validDate(now), events.count <= journal.limit,
              Set(events.map(\.id)).count == events.count,
              events.allSatisfy({ $0.valid && $0.scope == grant.scope &&
                  grant.allowedKinds.contains($0.kind) && $0.observedAt <= now }) else { throw ObservationIssue.invalid }
        var next = journal
        let previous = Dictionary(uniqueKeysWithValues: journal.entries.map { ($0.event.id, $0) })
        next.entries.removeAll { $0.event.scope == grant.scope }
        var accepted = 0, duplicates = 0
        for event in events {
            if let prior = previous[event.id] {
                guard prior.event == event else { throw ObservationIssue.duplicateConflict }
                next.entries.append(prior); duplicates += 1
            } else {
                next.entries.append(.init(event: event, acknowledged: false)); accepted += 1
            }
        }
        guard next.entries.count <= next.limit else { throw ObservationIssue.capacity }
        setStatus(&next, grant.scope, .ready, now, 0)
        try Task.checkCancellation()
        try commit(next, profileRevision: profileRevision)
        return .init(accepted: accepted, duplicates: duplicates, pending: next.pending.count)
    }

    /// Replace the bounded *visible* cache only. Absence does not imply
    /// deletion/read/completion in the external service. Same metadata retains
    /// its first-seen timestamp and ACK even after the cache is fetched again.
    package func replaceCacheSnapshot(_ events: [ObservationEvent], grant: ObservationGrant, now: Date, profileRevision: ObservationProfileRevision? = nil) throws -> ObservationReceipt {
        try reload()
        try Task.checkCancellation()
        guard [.calendar, .gmail, .todoist, .github, .university, .training, .goals, .macActivity, .dialogue].contains(grant.scope.source),
              journal.grants.contains(grant) else { throw ObservationIssue.staleGrant }
        guard ObservationEvent.validDate(now), events.count <= journal.limit,
              Set(events.map(\.id)).count == events.count,
              events.allSatisfy({ $0.valid && $0.scope == grant.scope &&
                  grant.allowedKinds.contains($0.kind) && $0.observedAt <= now }) else { throw ObservationIssue.invalid }
        var next = journal
        let previous = Dictionary(uniqueKeysWithValues: journal.entries.map { ($0.event.id, $0) })
        next.entries.removeAll { $0.event.scope == grant.scope }
        var accepted = 0, duplicates = 0
        for event in events {
            if let prior = previous[event.id] {
                let normalized = ObservationEvent(id: event.id, scope: event.scope, subject: event.subject,
                    kind: event.kind, observedAt: prior.event.observedAt, priority: event.priority,
                    dueAt: event.dueAt, startsAt: event.startsAt, endsAt: event.endsAt,
                    relatedGoal: event.relatedGoal, needsInterpretation: event.needsInterpretation, activityDigest: event.activityDigest)
                guard prior.event == normalized, prior.event.observedAt <= event.observedAt else { throw ObservationIssue.duplicateConflict }
                next.entries.append(prior); duplicates += 1
            } else {
                next.entries.append(.init(event: event, acknowledged: false)); accepted += 1
            }
        }
        guard next.entries.count <= next.limit else { throw ObservationIssue.capacity }
        setStatus(&next, grant.scope, .ready, now, 0)
        try Task.checkCancellation()
        try commit(next, profileRevision: profileRevision)
        return .init(accepted: accepted, duplicates: duplicates, pending: next.pending.count)
    }

    /// One explicitly invoked read, no retry. A revoked grant while awaiting
    /// an adapter discards its output, even if the scope was re-enabled.
    package func refresh(_ adapter: any ObservationAdapter, now: Date, profileRevision: ObservationProfileRevision? = nil) async throws -> ObservationReceipt {
        try reload()
        guard ObservationEvent.validDate(now) else { throw ObservationIssue.invalid }
        guard let grant = journal.grants.first(where: { $0.scope == adapter.scope }) else { throw ObservationIssue.denied }
        guard inFlight.insert(adapter.scope).inserted else { throw ObservationIssue.denied }
        defer { inFlight.remove(adapter.scope) }
        let events: [ObservationEvent]
        do { events = try await adapter.read(grant: grant, now: now) }
        catch {
            try reload()
            guard journal.grants.contains(grant), !Task.isCancelled else { throw ObservationIssue.staleGrant }
            var next = journal
            let failures = journal.statuses.first(where: { $0.scope == grant.scope })?.failures ?? 0
            setStatus(&next, grant.scope, .failed, now, min(100, failures + 1))
            try commit(next, profileRevision: profileRevision)
            throw ObservationIssue.adapter
        }
        try Task.checkCancellation()
        // Ingest reloads and validates the exact grant again before commit.
        return try ingest(events, grant: grant, now: now, profileRevision: profileRevision)
    }

    private func setStatus(_ state: inout ObservationJournal, _ scope: ObservationScope,
                           _ health: ObservationSourceHealth, _ now: Date, _ failures: Int) {
        state.statuses.removeAll(where: { $0.scope == scope })
        state.statuses.append(.init(scope: scope, health: health, lastAttempt: now, failures: failures))
    }
    private func commit(_ candidate: ObservationJournal, profileRevision: ObservationProfileRevision?) throws {
        guard candidate.valid else { throw ObservationIssue.invalid }
        let bytes = try JSONEncoder().encode(candidate)
        guard bytes.count <= 8_000_000 else { throw ObservationIssue.capacity }
        do {
            try storage.save(bytes, replacing: persistedBytes, profileRevision: profileRevision)
        } catch let issue as ObservationIssue { throw issue }
        catch { throw ObservationIssue.storage }
        persistedBytes = bytes
        journal = candidate
    }
}
