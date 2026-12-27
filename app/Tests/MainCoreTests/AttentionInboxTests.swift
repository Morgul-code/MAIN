import Foundation
import Testing
@testable import MainCore

struct AttentionInboxTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let scope = ObservationScope(source: .localTasks, id: UUID())
    private func entry(_ event: ObservationEvent, acknowledged: Bool = false) throws -> ObservationJournalEntry {
        // Use the journal's real Codable shape; acknowledgement is writable only in its host.
        let eventData = try JSONEncoder().encode(event)
        let object = try JSONSerialization.jsonObject(with: eventData)
        return try JSONDecoder().decode(ObservationJournalEntry.self, from: JSONSerialization.data(withJSONObject: ["event": object, "acknowledged": acknowledged]))
    }
    private func status(_ health: ObservationSourceHealth = .ready) -> ObservationSourceStatus {
        .init(scope: scope, health: health, lastAttempt: now, failures: 0)
    }
    @Test func conflictRetainsReviewedContextButAcknowledgesOnlyPending() throws {
        let a = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .appointment, observedAt: now,
                                 startsAt: now.addingTimeInterval(10), endsAt: now.addingTimeInterval(200))
        let b = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .appointment, observedAt: now,
                                 startsAt: now.addingTimeInterval(50), endsAt: now.addingTimeInterval(500))
        let rows = try [entry(a, acknowledged: true), entry(b)]
        let full = AttentionEngine().evaluate([a,b], now: now)
        let assessment = AttentionAssessment(groups: full.groups, processedIDs: [b.id])
        let groups = try #require(AttentionInbox.groups(status: status(), entries: rows, assessment: assessment))
        #expect(groups.count == 1)
        #expect(groups[0].pendingIDs == [b.id])
        #expect(Set(groups[0].rows.map(\.id)) == [a.id,b.id])
        #expect(groups[0].level == .urgent && groups[0].nextStep.contains("интервалы"))
    }
    @Test func incompleteOrStaleScopeFailsClosed() throws {
        let a = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .taskChanged, observedAt: now)
        let rows = try [entry(a)]
        let full = AttentionEngine().evaluate([a], now: now)
        #expect(AttentionInbox.groups(status: status(.failed), entries: rows, assessment: full) == nil)
        #expect(AttentionInbox.groups(status: status(), entries: [], assessment: full) == nil)
        #expect(AttentionInbox.groups(status: status(), entries: rows, assessment: .init(groups: [], processedIDs: [a.id])) == nil)
        #expect(AttentionInbox.groups(status: status(), entries: rows, assessment: .init(groups: full.groups + full.groups, processedIDs: [a.id])) == nil)
        let other = ObservationSourceStatus(scope: .init(source: .localTasks, id: UUID()), health: .ready, lastAttempt: now, failures: 0)
        #expect(AttentionInbox.groups(status: other, entries: rows, assessment: full) == nil)
    }
    @Test func routineAndDomainSuggestionsMakeNoUnsupportedClaims() throws {
        let a = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .taskChanged, observedAt: now)
        let rows = try [entry(a)]
        let groups = try #require(AttentionInbox.groups(status: status(), entries: rows, assessment: AttentionEngine().evaluate([a], now: now)))
        #expect(groups.count == 1 && groups[0].level == .routine)
        #expect(AttentionInbox.nextStep([.trainingDiaryGap]).contains("не оценивает реальные тренировки"))
        #expect(AttentionInbox.nextStep([.localGradeBelowThreshold]).contains("не официальная оценка"))
        #expect(AttentionInbox.nextStep([.interpretation]).contains("Модель не вызывалась"))
    }
    @Test func largeGroupsAreReviewedInBoundedPendingBatches() throws {
        let subject = UUID()
        let events = (0..<35).map { offset in
            ObservationEvent(id: UUID(), scope: scope, subject: subject, kind: .taskChanged,
                observedAt: now.addingTimeInterval(-Double(offset)), priority: .important)
        }
        let rows = try events.enumerated().map { try entry($0.element, acknowledged: $0.offset < 5) }
        let pending = Set(events.dropFirst(5).map(\.id))
        let full = AttentionEngine().evaluate(events, now: now)
        let groups = try #require(AttentionInbox.groups(status: status(), entries: rows, assessment: .init(groups: full.groups, processedIDs: pending)))
        #expect(groups.count == 1 && groups[0].visibleRows.count == 20)
        #expect(groups[0].visiblePendingIDs.count == 20 && groups[0].visiblePendingIDs.isSubset(of: pending))
        #expect(pending.subtracting(groups[0].visiblePendingIDs).count == 10)
    }

}
