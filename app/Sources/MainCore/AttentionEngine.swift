import Foundation

package enum AttentionReason: String, Codable, CaseIterable, Sendable {
    case urgent, deadlineNear, overdue, important, goal, scheduleConflict, repeatedProblem, interpretation
    case localGradeBelowThreshold, trainingDiaryGap, goalReviewDue
}
package enum AttentionLevel: Int, Codable, Sendable { case routine, digest, review, urgent }

/// Metadata only: no prompt construction or automatic decision execution.
package struct AttentionGroup: Equatable, Sendable {
    package let eventIDs: [UUID]
    package let reasons: [AttentionReason]
    package let level: AttentionLevel
    package let needsThought: Bool
    package let suggestNotification: Bool
}
package struct AttentionAssessment: Equatable, Sendable {
    package let groups: [AttentionGroup]
    /// Pending IDs can be acknowledged once this result has been stored by
    /// the host. Unacknowledged inputs are replayed after restart.
    package let processedIDs: Set<UUID>
}
package struct AttentionEngine: Sendable {
    package init() {}
    /// Work against latest metadata per scope + subject; old revisions do not
    /// create false schedule conflicts. Group events across a bounded horizon.
    package func evaluate(_ events: [ObservationEvent], now: Date) -> AttentionAssessment {
        guard ObservationEvent.validDate(now), events.count <= 4096,
              Set(events.map(\.id)).count == events.count,
              events.allSatisfy({ $0.valid && $0.observedAt <= now }) else {
            return .init(groups: [], processedIDs: [])
        }
        struct Key: Hashable { let scope: ObservationScope; let subject: UUID; let kind: ObservationKind }
        let keyed = Dictionary(grouping: events, by: { Key(scope: $0.scope, subject: $0.subject, kind: $0.kind) })
        let latest = keyed.values.compactMap { rows in rows.max(by: {
            $0.observedAt == $1.observedAt ? $0.id.uuidString < $1.id.uuidString : $0.observedAt < $1.observedAt
        }) }
        var reasons: [UUID: Set<AttentionReason>] = [:]
        for row in latest {
            var out = Set<AttentionReason>()
            if row.priority == .urgent { out.insert(.urgent) }
            if row.priority == .important { out.insert(.important) }
            if row.relatedGoal { out.insert(.goal) }
            if row.needsInterpretation { out.insert(.interpretation) }
            if row.kind == .courseThresholdRisk { out.insert(.localGradeBelowThreshold) }
            if row.kind == .trainingDiaryGap { out.insert(.trainingDiaryGap) }
            if row.kind == .goalReview, let due = row.dueAt, due <= now { out.insert(.goalReviewDue) }

            if let due = row.dueAt {
                if due <= now { out.insert(.overdue) }
                else if due.timeIntervalSince(now) <= 86_400 { out.insert(.deadlineNear) }
            }
            if row.kind == .problem {
                let key = Key(scope: row.scope, subject: row.subject, kind: row.kind)
                let count = keyed[key, default: []].filter { now.timeIntervalSince($0.observedAt) <= 7 * 86_400 }.count
                if count >= 3 { out.insert(.repeatedProblem) }
            }
            reasons[row.id] = out
        }
        let appointments = latest.filter { $0.kind == .appointment && ($0.endsAt ?? now) > now }
            .sorted { ($0.startsAt ?? now) < ($1.startsAt ?? now) }
        var links: [UUID: Set<UUID>] = [:]
        func link(_ a: UUID, _ b: UUID) {
            links[a, default: []].insert(b)
            links[b, default: []].insert(a)
        }
        // Interval sweep: connect to the latest-ending overlapping interval.
        // This is enough for exact transitive conflict components and avoids
        // allocating all O(n²) edges when a calendar is densely occupied.
        var longest: ObservationEvent?
        for row in appointments {
            if let prior = longest, let end = prior.endsAt, let start = row.startsAt, start < end {
                reasons[prior.id, default: []].insert(.scheduleConflict)
                reasons[row.id, default: []].insert(.scheduleConflict)
                link(prior.id, row.id)
                if (row.endsAt ?? now) > end { longest = row }
            } else { longest = row }
        }
        // Same opaque subject can have both deadline and task-status records.
        // Link across kinds within the same explicit source scope.
        struct Subject: Hashable { let scope: ObservationScope; let subject: UUID }
        for rows in Dictionary(grouping: latest, by: { Subject(scope: $0.scope, subject: $0.subject) }).values {
            if let first = rows.first {
                for row in rows.dropFirst() { link(first.id, row.id) }
            }
        }

        // Connected conflict sets become one group. Revisions for the same
        // subject stay linked and count only once in the priority calculation.
        var seen = Set<UUID>(), groups: [AttentionGroup] = []
        let byID = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
        for row in latest.sorted(by: { $0.id.uuidString < $1.id.uuidString }) where !seen.contains(row.id) {
            var queue = [row.id], component = Set<UUID>()
            while let next = queue.popLast() {
                guard component.insert(next).inserted else { continue }
                queue.append(contentsOf: links[next, default: []].subtracting(component))
            }
            seen.formUnion(component)
            var refs = Set<UUID>(), why = Set<AttentionReason>()
            for id in component {
                guard let event = byID[id] else { continue }
                let key = Key(scope: event.scope, subject: event.subject, kind: event.kind)
                refs.formUnion(keyed[key, default: []].map(\.id))
                why.formUnion(reasons[id, default: []])
            }
            let level: AttentionLevel
            if why.contains(.urgent) || why.contains(.overdue) || why.contains(.scheduleConflict) { level = .urgent }
            else if why.contains(.deadlineNear) || why.contains(.repeatedProblem) || why.contains(.interpretation) ||
                why.contains(.localGradeBelowThreshold) || why.contains(.trainingDiaryGap) { level = .review }
            else if !why.isEmpty { level = .digest }
            else { level = .routine }
            // Deadlines/conflicts are deterministic; don't pay for a model.
            // Only explicit semantic demand or recurrent problems warrant thought.
            let thought = why.contains(.interpretation) || why.contains(.repeatedProblem)
            groups.append(.init(eventIDs: refs.sorted { $0.uuidString < $1.uuidString },
                                reasons: why.sorted { $0.rawValue < $1.rawValue }, level: level,
                                needsThought: thought, suggestNotification: level.rawValue >= AttentionLevel.review.rawValue))
        }
        groups.sort {
            $0.level.rawValue == $1.level.rawValue
                ? ($0.eventIDs.first?.uuidString ?? "") < ($1.eventIDs.first?.uuidString ?? "")
                : $0.level.rawValue > $1.level.rawValue
        }
        return .init(groups: groups, processedIDs: Set(events.map(\.id)))
    }
}

/// The thought boundary is a budget/routing input, never a provider call.
/// The host must apply current local permissions and budget before considering
/// any semantic analysis. Event identifiers alone are not model context.
package struct ObservationThoughtRequest: Equatable, Sendable {
    package let eventIDs: [UUID]
    package let reasons: [AttentionReason]
}
package enum ObservationThoughtPlanner {
    package static func requests(_ assessment: AttentionAssessment) -> [ObservationThoughtRequest] {
        assessment.groups.filter(\.needsThought).map { .init(eventIDs: $0.eventIDs, reasons: $0.reasons) }
    }
}
/// Action boundary remains a suggestion with no executable authority.
package struct ObservationActionSuggestion: Equatable, Sendable {
    package let eventIDs: [UUID]
    package let level: AttentionLevel
    package let reasons: [AttentionReason]
}
package enum ObservationActionPlanner {
    package static func suggestions(_ assessment: AttentionAssessment) -> [ObservationActionSuggestion] {
        assessment.groups.filter(\.suggestNotification).map {
            .init(eventIDs: $0.eventIDs, level: $0.level, reasons: $0.reasons)
        }
    }
}
