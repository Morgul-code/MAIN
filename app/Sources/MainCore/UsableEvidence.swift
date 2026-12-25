import Foundation
import MainDomain

// Resolve the entire dependency graph once, fail closed on ambiguous identity
// and cycles. A shared chain of summaries must not grow exponentially with
// every parent reference. This describes eligibility only, not a new grant.
enum UsableEvidence {
    static func rows(_ current: [Record], owner: UUID, queued: Set<UUID>, grants: Grants,
                     connected: Bool, now: Date) -> [Record] {
        guard current.allSatisfy({ $0.owner == owner }),
              Set(current.map(\.id)).count == current.count else { return [] }
        let index = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let valid = Set(current.compactMap { item -> UUID? in
            guard let d = item.current, d.active, d.review.map({ $0 > now }) ?? true,
                  (try? d.validate()) != nil else { return nil }
            return item.id
        })
        var waiting: [UUID: Int] = [:]
        var children: [UUID: [UUID]] = [:]
        var ready: [UUID] = []
        func validParent(_ id: UUID, of d: Draft) -> Record? {
            guard valid.contains(id), let p = index[id], let prior = p.current,
                  prior.localContext, prior.sensitivity == d.sensitivity else { return nil }
            return p
        }
        for item in current {
            guard valid.contains(item.id), let d = item.current, !queued.contains(item.id),
                  !grants.blockedContext.contains(d.category), connected || d.sensitivity == .device else { continue }
            var parents = Set(d.derivedFrom)
            guard !parents.contains(item.id), parents.allSatisfy({ id in
                guard let prior = validParent(id, of: d)?.current else { return false }
                return prior.kind != .hypothesis
            }) else { continue }
            if let sourceID = d.booking?.related {
                guard sourceID != item.id, let parent = validParent(sourceID, of: d),
                      parent.revision == d.booking?.relatedRevision,
                      let kind = parent.current?.kind, [.course, .job, .workout, .goal].contains(kind) else { continue }
                parents.insert(sourceID)
            }
            waiting[item.id] = parents.count
            if parents.isEmpty { ready.append(item.id) }
            for parent in parents { children[parent, default: []].append(item.id) }
        }
        var allowed = Set<UUID>()
        var cursor = 0
        while cursor < ready.count {
            let id = ready[cursor]
            cursor += 1
            guard allowed.insert(id).inserted else { continue }
            for child in children[id, default: []] {
                guard let count = waiting[child], count > 0 else { continue }
                waiting[child] = count - 1
                if count == 1 { ready.append(child) }
            }
        }
        // Unvisited nodes have a cycle, a revoked or missing parent, or a
        // dependency ultimately blocked by the current permission scope.
        return current.filter { allowed.contains($0.id) }
    }
}
