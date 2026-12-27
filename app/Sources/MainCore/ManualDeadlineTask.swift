import Foundation
import MainDomain

/// Owner-reviewed, deterministic proposal. The only copied information is
/// the timestamp and a generic label for a manually entered metadata source.
package struct ManualDeadlineTaskPreview: Equatable, Sendable {
    package let title: String
    package let due: Date
    let event: ObservationEvent
    let grant: ObservationGrant
    let profile: UUID
    let generation: Int

    init(event: ObservationEvent, grant: ObservationGrant, profile: UUID, generation: Int) throws {
        guard event.valid, event.kind == .deadline, let due = event.dueAt,
              [.mobile, .finance].contains(event.scope.source), grant.scope == event.scope,
              grant.allowedKinds.contains(.deadline) else { throw ObservationIssue.denied }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        title = (event.scope.source == .finance ? "Проверить финансовый срок" : "Проверить мобильный срок") + " · " + format.string(from: due)
        self.due = due
        self.event = event
        self.grant = grant
        self.profile = profile
        self.generation = generation
    }

    func draft(now: Date) throws -> Draft {
        var draft = Draft(title, kind: .task)
        draft.sensitivity = .device
        draft.observed = now
        draft.due = due
        draft.source = "Ручной срок · явное подтверждение владельца"
        try draft.validate()
        return draft
    }
}
