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
                Self.opaque("event/" + record.id.uuidString + "/" + String(record.revision) +
                    "/" + kind.rawValue, key: identityKey)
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
