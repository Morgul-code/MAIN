import Foundation
import Testing
@testable import MainCore

struct DialogueObservationPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func descriptor(id: UUID = UUID(), saved: Date? = nil, local: Bool = true,
                            audience: Bool = false, excluded: Bool = false, pairs: [UUID] = [UUID()]) -> DialogueArchiveMetadata {
        .init(archiveID: id, saved: saved ?? now, localRoute: local, hasAudience: audience,
              containsDisplayOnlyOrAttachments: excluded, pairIDs: pairs)
    }
    @Test func onlyCurrentOrdinaryLocalUnboundArchivesAreEligible() throws {
        let eligible = descriptor(), repeatedPair = UUID()
        let rows = [eligible, descriptor(local: false), descriptor(audience: true), descriptor(excluded: true),
                    descriptor(saved: now.addingTimeInterval(-DialogueObservationPolicy.retention)),
                    descriptor(saved: now.addingTimeInterval(1)), descriptor(pairs: []),
                    descriptor(pairs: [repeatedPair, repeatedPair]),
                    descriptor(pairs: (0...40).map { _ in UUID() })]
        #expect(try DialogueObservationPolicy.eligible(rows, now: now) == [eligible])
        #expect(try DialogueObservationPolicy.eligible([], now: now).isEmpty)
    }
    @Test func duplicateArchiveIdentityAndOversizedSnapshotFailClosed() throws {
        let id = UUID()
        #expect(throws: ObservationIssue.invalid) {
            _ = try DialogueObservationPolicy.eligible([descriptor(id: id), descriptor(id: id)], now: now)
        }
        #expect(throws: ObservationIssue.invalid) {
            _ = try DialogueObservationPolicy.eligible((0...20).map { _ in descriptor() }, now: now)
        }
    }
    @Test func routineDialogueMetadataNeverRequestsThoughtOrNotification() {
        let event = ObservationEvent(id: UUID(), scope: .init(source: .dialogue,id: UUID()), subject: UUID(),
                                     kind: .dialogue, observedAt: now)
        let assessment = AttentionEngine().evaluate([event], now: now)
        #expect(assessment.groups.count == 1 && assessment.groups.first?.level == .routine)
        #expect(assessment.groups.first?.reasons.isEmpty == true)
        #expect(assessment.groups.first?.suggestNotification == false)
        #expect(ObservationThoughtPlanner.requests(assessment).isEmpty)
    }
}
