import Foundation
import Testing
@testable import MainCore

private final class ObservationFixtureStore: ObservationStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var fail = false
    private var competingWrite: Data?
    init(_ initial: Data? = nil) { data = initial }
    func load() throws -> Data? { lock.withLock { data } }
    func save(_ bytes: Data, replacing expected: Data?, profileRevision: ObservationProfileRevision?) throws {
        try lock.withLock {
            if fail { throw ObservationIssue.storage }
            if let competingWrite {
                data = competingWrite
                self.competingWrite = nil
            }
            guard data == expected else { throw ObservationIssue.staleGrant }
            data = bytes
        }
    }
    func setFailure(_ enabled: Bool) { lock.withLock { fail = enabled } }
    func replaceData(_ bytes: Data?) { lock.withLock { data = bytes } }
    func competeOnNextSave(_ bytes: Data) { lock.withLock { competingWrite = bytes } }
}
private actor ObservationFixtureAdapter: ObservationAdapter {
    nonisolated let scope: ObservationScope
    private let events: [ObservationEvent]
    private let fails: Bool
    private var calls = 0
    init(scope: ObservationScope, events: [ObservationEvent], fails: Bool = false) {
        self.scope = scope; self.events = events; self.fails = fails
    }
    func read(grant: ObservationGrant, now: Date) async throws -> [ObservationEvent] {
        calls += 1
        if fails { throw ObservationIssue.adapter }
        return events
    }
    func count() -> Int { calls }
}
private actor ObservationBlockingAdapter: ObservationAdapter {
    nonisolated let scope: ObservationScope
    private var continuation: CheckedContinuation<[ObservationEvent], Never>?
    init(_ scope: ObservationScope) { self.scope = scope }
    func read(grant: ObservationGrant, now: Date) async throws -> [ObservationEvent] {
        await withCheckedContinuation { continuation = $0 }
    }
    func waiting() -> Bool { continuation != nil }
    func resume(_ event: ObservationEvent) { continuation?.resume(returning: [event]); continuation = nil }
}

struct ObservationEngineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func event(_ scope: ObservationScope, subject: UUID = UUID(), id: UUID = UUID(),
                       kind: ObservationKind = .taskChanged, due: Date? = nil) -> ObservationEvent {
        .init(id: id, scope: scope, subject: subject, kind: kind, observedAt: now, dueAt: due)
    }

    @Test func explicitOptInDedupReplayAndRevoke() async throws {
        let store = ObservationFixtureStore(), scope = ObservationScope(source: .todoist, id: UUID())
        let e = event(scope), adapter = ObservationFixtureAdapter(scope: scope, events: [e,e])
        let first = try ObservationService(storage: store, limit: 4)
        #expect(await first.status(scope).health == .disabled)
        await #expect(throws: ObservationIssue.denied) { _ = try await first.refresh(adapter, now: now) }
        #expect(await adapter.count() == 0)
        let grant = try await first.enable(scope: scope, kinds: [.taskChanged])
        #expect(await first.status(scope).health == .idle)
        let receipt = try await first.refresh(adapter, now: now)
        #expect(receipt.accepted == 1 && receipt.duplicates == 1 && receipt.pending == 1)
        #expect(await first.status(scope).health == .ready)
        let restarted = try ObservationService(storage: store, limit: 4)
        #expect(await restarted.pending() == [e])
        try await restarted.acknowledge([e.id], grant: grant)
        #expect(await restarted.pending().isEmpty)
        let duplicate = try await restarted.ingest([e], grant: grant, now: now)
        #expect(duplicate.duplicates == 1 && duplicate.accepted == 0)
        try await restarted.disable(scope: scope)
        #expect(await restarted.snapshot().entries.isEmpty)
        await #expect(throws: ObservationIssue.staleGrant) { _ = try await restarted.ingest([e], grant: grant, now: now) }
        #expect(await restarted.status(scope).health == .disabled)
    }

    @Test func staleAcknowledgementCannotHideNewGrantEventsOrOtherScope() async throws {
        let store = ObservationFixtureStore()
        let scope = ObservationScope(source: .localTasks, id: UUID())
        let other = ObservationScope(source: .calendar, id: UUID())
        let service = try ObservationService(storage: store, limit: 4)
        let oldGrant = try await service.enable(scope: scope, kinds: [.taskChanged])
        let first = event(scope), unrelated = event(other)
        _ = try await service.replaceLocalTasks([first], grant: oldGrant, now: now)
        try await service.disable(scope: scope)
        let newGrant = try await service.enable(scope: scope, kinds: [.taskChanged])
        _ = try await service.replaceLocalTasks([first], grant: newGrant, now: now)
        let otherGrant = try await service.enable(scope: other, kinds: [.taskChanged])
        _ = try await service.ingest([unrelated], grant: otherGrant, now: now)
        await #expect(throws: ObservationIssue.staleGrant) {
            try await service.acknowledge([first.id], grant: oldGrant)
        }
        await #expect(throws: ObservationIssue.invalid) {
            try await service.acknowledge([first.id, unrelated.id], grant: newGrant)
        }
        #expect(Set(await service.pending().map(\.id)) == [first.id, unrelated.id])
        try await service.acknowledge([first.id], grant: newGrant)
        #expect(await service.pending() == [unrelated])
    }

    @Test func localAuthoritativeRefreshPreservesUnchangedACKAndRemovesObsoleteRows() async throws {
        let store = ObservationFixtureStore(), scope = ObservationScope(source: .localTasks, id: UUID())
        let service = try ObservationService(storage: store, limit: 3)
        let grant = try await service.enable(scope: scope, kinds: [.taskChanged])
        let a = event(scope), b = event(scope), updated = event(scope, subject: b.subject)
        _ = try await service.replaceLocalTasks([a,b], grant: grant, now: now)
        try await service.acknowledge([a.id], grant: grant)
        let result = try await service.replaceLocalTasks([a,updated], grant: grant, now: now)
        #expect(result.accepted == 1 && result.duplicates == 1 && result.pending == 1)
        #expect(await service.pending() == [updated])
        let restarted = try ObservationService(storage: store, limit: 3)
        #expect(await restarted.pending() == [updated])
        store.setFailure(true)
        await #expect(throws: ObservationIssue.storage) {
            _ = try await restarted.replaceLocalTasks([], grant: grant, now: now)
        }
        #expect(await restarted.pending() == [updated])
        store.setFailure(false)
        _ = try await restarted.replaceLocalTasks([], grant: grant, now: now)
        #expect(await restarted.snapshot().entries.isEmpty)
    }

    @Test func cacheSnapshotPreservesFirstSeenAndACKAndReplacesBinding() async throws {
        let store = ObservationFixtureStore()
        let scope = ObservationScope(source: .gmail, id: UUID())
        let service = try ObservationService(storage: store, limit: 3)
        let grant = try await service.enableCache(scope: scope, kinds: [.message])
        let event = event(scope, kind: .message)
        _ = try await service.replaceCacheSnapshot([event], grant: grant, now: now)
        try await service.acknowledge([event.id], grant: grant)
        let later = now.addingTimeInterval(60)
        let same = ObservationEvent(id: event.id, scope: scope, subject: event.subject, kind: .message, observedAt: later)
        let receipt = try await service.replaceCacheSnapshot([same], grant: grant, now: later)
        #expect(receipt.duplicates == 1 && receipt.pending == 0)
        let restarted = try ObservationService(storage: store, limit: 3)
        #expect(await restarted.snapshot().entries.first?.event.observedAt == now)
        #expect(await restarted.pending().isEmpty)
        let newScope = ObservationScope(source: .gmail, id: UUID())
        let replacement = try await restarted.enableCache(scope: newScope, kinds: [.message])
        #expect(await restarted.snapshot().entries.isEmpty)
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await restarted.replaceCacheSnapshot([same], grant: grant, now: later)
        }
        let fresh = ObservationEvent(id: UUID(), scope: newScope, subject: UUID(), kind: .message, observedAt: later)
        _ = try await restarted.replaceCacheSnapshot([fresh], grant: replacement, now: later)
        _ = try await restarted.replaceCacheSnapshot([], grant: replacement, now: later)
        #expect(await restarted.pending().isEmpty)
        try await restarted.disableCache(source: .gmail)
        #expect(await restarted.status(newScope).health == .disabled)
    }

    @Test func capacityAndStorageFailureNeverDropPending() async throws {
        let store = ObservationFixtureStore(), scope = ObservationScope(source: .calendar, id: UUID())
        let service = try ObservationService(storage: store, limit: 2)
        let grant = try await service.enable(scope: scope, kinds: [.taskChanged])
        let a = event(scope), b = event(scope), c = event(scope)
        _ = try await service.ingest([a,b], grant: grant, now: now)
        await #expect(throws: ObservationIssue.capacity) { _ = try await service.ingest([c], grant: grant, now: now) }
        #expect(await service.pending() == [a,b])
        store.setFailure(true)
        await #expect(throws: ObservationIssue.storage) { try await service.acknowledge([a.id], grant: grant) }
        #expect(await service.pending() == [a,b])
        store.setFailure(false)
        try await service.acknowledge([a.id], grant: grant)
        _ = try await service.ingest([c], grant: grant, now: now)
        #expect(await service.pending() == [b,c])
        let restored = try ObservationService(storage: store, limit: 2)
        #expect(await restored.pending() == [b,c])
    }

    @Test func invalidWrongScopeAndConflictingDuplicateRejectWholeBatch() async throws {
        let scope = ObservationScope(source: .github, id: UUID())
        let service = try ObservationService(storage: ObservationFixtureStore(), limit: 4)
        let grant = try await service.enable(scope: scope, kinds: [.taskChanged])
        let first = event(scope), conflict = event(scope, id: first.id)
        await #expect(throws: ObservationIssue.duplicateConflict) {
            _ = try await service.ingest([first, conflict], grant: grant, now: now)
        }
        let wrong = event(.init(source: .github, id: UUID()))
        await #expect(throws: ObservationIssue.invalid) { _ = try await service.ingest([first,wrong], grant: grant, now: now) }
        #expect(await service.pending().isEmpty)
        let invalid = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .appointment,
            observedAt: now, startsAt: now, endsAt: now)
        #expect(!invalid.valid)
        #expect(throws: ObservationIssue.corruptStore) {
            _ = try ObservationService(storage: ObservationFixtureStore(Data("not-json".utf8)), limit: 4)
        }
    }

    @Test func adapterFailureRecordedWithoutRetryAndRevocationDiscardsInflight() async throws {
        let scope = ObservationScope(source: .gmail, id: UUID()), store = ObservationFixtureStore()
        let service = try ObservationService(storage: store, limit: 4)
        _ = try await service.enable(scope: scope, kinds: [.taskChanged])
        let failure = ObservationFixtureAdapter(scope: scope, events: [], fails: true)
        await #expect(throws: ObservationIssue.adapter) { _ = try await service.refresh(failure, now: now) }
        #expect(await failure.count() == 1)
        let reopened = try ObservationService(storage: store, limit: 4)
        #expect(await reopened.status(scope).health == .failed)
        #expect(await reopened.status(scope).failures == 1)
        let blocking = ObservationBlockingAdapter(scope)
        let task = Task { try await reopened.refresh(blocking, now: now) }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await blocking.waiting()) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await blocking.waiting())
        try await reopened.disable(scope: scope)
        _ = try await reopened.enable(scope: scope, kinds: [.taskChanged])
        await blocking.resume(event(scope))
        await #expect(throws: ObservationIssue.staleGrant) { _ = try await task.value }
        #expect(await reopened.pending().isEmpty)
    }

    @Test func twoObserversReloadACKsAndRejectOldGrantEpoch() async throws {
        let store = ObservationFixtureStore(), scope = ObservationScope(source: .todoist, id: UUID())
        let first = try ObservationService(storage: store, limit: 6)
        let old = try await first.enableCache(scope: scope, kinds: [.taskChanged])
        let event = event(scope)
        _ = try await first.replaceCacheSnapshot([event], grant: old, now: now)
        let second = try ObservationService(storage: store, limit: 6)

        try await first.acknowledge([event.id], grant: old)
        let replacement = try await second.replaceCacheSnapshot([event], grant: old, now: now)
        #expect(replacement.pending == 0 && replacement.duplicates == 1)
        #expect(await first.pending().isEmpty)
        #expect(await second.pending().isEmpty)

        try await first.disableCache(source: scope.source)
        #expect(await second.snapshot().grants.isEmpty)
        #expect(await second.snapshot().entries.isEmpty)
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await second.replaceCacheSnapshot([event], grant: old, now: now)
        }
        let fresh = try await first.enableCache(scope: scope, kinds: [.taskChanged])
        #expect(fresh != old)
        _ = try await first.replaceCacheSnapshot([event], grant: fresh, now: now)
        await #expect(throws: ObservationIssue.staleGrant) {
            try await second.acknowledge([event.id], grant: old)
        }
        #expect(await second.pending() == [event])
        let third = try ObservationService(storage: store, limit: 6)
        #expect(await third.snapshot().grants == [fresh])
        #expect(await third.pending() == [event])
    }

    @Test func concurrentCASConflictDoesNotRollbackRevocation() async throws {
        let store = ObservationFixtureStore(), scope = ObservationScope(source: .gmail, id: UUID())
        let first = try ObservationService(storage: store, limit: 6)
        let old = try await first.enableCache(scope: scope, kinds: [.message])
        let current = try #require(try store.load())
        // Build a valid competing revocation in a separate synthetic store.
        let otherStore = ObservationFixtureStore(current)
        let other = try ObservationService(storage: otherStore, limit: 6)
        try await other.disableCache(source: scope.source)
        let revoked = try #require(try otherStore.load())

        // Simulate other process committing between this operation's read
        // and storage CAS. Even a fresh grant check cannot authorize stale write.
        store.competeOnNextSave(revoked)
        let e = event(scope, kind: .message)
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await first.replaceCacheSnapshot([e], grant: old, now: now)
        }
        #expect(try store.load() == revoked)
        #expect(await first.snapshot().grants.isEmpty)
        #expect(await first.pending().isEmpty)
    }

    @Test func staleAdapterCannotReplayAfterOtherObserverRegrantsAndCorruptionHidesOldData() async throws {
        let store = ObservationFixtureStore(), scope = ObservationScope(source: .gmail, id: UUID())
        let first = try ObservationService(storage: store, limit: 6)
        let grant = try await first.enableCache(scope: scope, kinds: [.message])
        let e = event(scope, kind: .message)
        _ = try await first.ingest([e], grant: grant, now: now)
        let second = try ObservationService(storage: store, limit: 6)
        let blocking = ObservationBlockingAdapter(scope)
        let task = Task { try await first.refresh(blocking, now: now) }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await blocking.waiting()) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await blocking.waiting())
        try await second.disableCache(source: scope.source)
        let fresh = try await second.enableCache(scope: scope, kinds: [.message])
        await blocking.resume(e)
        await #expect(throws: ObservationIssue.staleGrant) { _ = try await task.value }
        #expect(await first.pending().isEmpty)
        _ = try await second.ingest([e], grant: fresh, now: now)
        #expect(await first.pending() == [e])

        store.replaceData(Data("corrupt".utf8))
        #expect(await first.snapshot().entries.isEmpty)
        #expect(await first.snapshot().grants.isEmpty)
        await #expect(throws: ObservationIssue.corruptStore) { _ = try await first.checkedSnapshot() }
        await #expect(throws: ObservationIssue.corruptStore) {
            _ = try await second.ingest([e], grant: fresh, now: now)
        }
        #expect(try store.load() == Data("corrupt".utf8))
        store.replaceData(nil)
        await #expect(throws: ObservationIssue.corruptStore) { _ = try await first.checkedSnapshot() }
        #expect(await first.pending().isEmpty)
    }

    @Test func attentionUsesNoThoughtForDeadlinesAndGroupsConflict() throws {
        let scope = ObservationScope(source: .calendar, id: UUID())
        let first = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .appointment,
            observedAt: now, startsAt: now.addingTimeInterval(60), endsAt: now.addingTimeInterval(3600))
        let second = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .appointment,
            observedAt: now, startsAt: now.addingTimeInterval(120), endsAt: now.addingTimeInterval(7200))
        let due = event(scope, kind: .deadline, due: now.addingTimeInterval(120))
        let result = AttentionEngine().evaluate([first, second, due], now: now)
        #expect(result.groups.count == 2 && result.processedIDs.count == 3)
        let conflict = try #require(result.groups.first)
        #expect(conflict.level == .urgent && conflict.reasons == [.scheduleConflict])
        #expect(Set(conflict.eventIDs) == [first.id, second.id])
        #expect(ObservationThoughtPlanner.requests(result).isEmpty)
        #expect(ObservationActionPlanner.suggestions(result).count == 2)
    }

    @Test func repeatedProblemsAggregateAndRoutineNeverTriggersThought() throws {
        let scope = ObservationScope(source: .training, id: UUID()), subject = UUID()
        let rows = (0..<3).map { offset in ObservationEvent(id: UUID(), scope: scope, subject: subject,
             kind: .problem, observedAt: now.addingTimeInterval(Double(-offset*3600))) }
        let quiet = event(scope, kind: .training)
        let result = AttentionEngine().evaluate(rows + [quiet], now: now)
        let group = try #require(result.groups.first)
        #expect(group.eventIDs.count == 3 && group.reasons == [.repeatedProblem])
        #expect(ObservationThoughtPlanner.requests(result).count == 1)
        #expect(ObservationActionPlanner.suggestions(result).count == 1)
        #expect(AttentionEngine().evaluate([quiet,quiet], now: now).processedIDs.isEmpty)
    }
}
