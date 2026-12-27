import Foundation

/// Volatile archive metadata only. Pair IDs are used solely as input to the
/// profile-keyed HMAC version, never stored raw or given to a model.
package struct DialogueArchiveMetadata: Equatable, Sendable {
    package let archiveID: UUID
    package let saved: Date
    package let localRoute: Bool
    package let hasAudience: Bool
    package let containsDisplayOnlyOrAttachments: Bool
    package let pairIDs: [UUID]

    package init(archiveID: UUID, saved: Date, localRoute: Bool, hasAudience: Bool,
                 containsDisplayOnlyOrAttachments: Bool, pairIDs: [UUID]) {
        self.archiveID = archiveID; self.saved = saved; self.localRoute = localRoute
        self.hasAudience = hasAudience; self.containsDisplayOnlyOrAttachments = containsDisplayOnlyOrAttachments
        self.pairIDs = pairIDs
    }
}
package enum DialogueObservationPolicy {
    package static let archiveLimit = 20
    package static let pairLimit = 40
    package static let retention: TimeInterval = 30 * 86_400

    /// Existing archive bounds/protection remain authoritative. Absence is
    /// never evidence that a conversation did not take place.
    package static func eligible(_ rows: [DialogueArchiveMetadata], now: Date) throws -> [DialogueArchiveMetadata] {
        guard ObservationEvent.validDate(now), rows.count <= archiveLimit,
              Set(rows.map(\.archiveID)).count == rows.count else { throw ObservationIssue.invalid }
        return rows.filter {
            $0.localRoute && !$0.hasAudience && !$0.containsDisplayOnlyOrAttachments &&
                ObservationEvent.validDate($0.saved) && $0.saved <= now &&
                now.timeIntervalSince($0.saved) < retention &&
                (1...pairLimit).contains($0.pairIDs.count) && Set($0.pairIDs).count == $0.pairIDs.count
        }
    }
}
