import Foundation

/// A volatile permission for processing newly fetched, already authorized
/// caches in one visible source panel. No timers, connector or LLM calls.
package struct ForegroundCacheSession: Sendable {
    package struct Scope: Equatable, Sendable {
        package let profile: UUID
        package let generation: Int
        package let binding: String
        package let grant: UUID
        package init(profile: UUID, generation: Int, binding: String, grant: UUID) {
            self.profile = profile; self.generation = generation; self.binding = binding; self.grant = grant
        }
    }
    package static let limit = 12
    package static let lifetime: TimeInterval = 1800
    package static let minimumSpacing: TimeInterval = 15
    package let scope: Scope
    private let started: TimeInterval
    private var lastAttempt: TimeInterval?
    private var lastSeen: Date
    package private(set) var attempts = 0

    package init?(scope: Scope, initialFetched: Date, monotonic: TimeInterval) {
        guard monotonic.isFinite, monotonic >= 0, initialFetched.timeIntervalSince1970.isFinite else { return nil }
        self.scope = scope; started = monotonic; lastSeen = initialFetched
    }

    package func current(scope: Scope, active: Bool, monotonic: TimeInterval) -> Bool {
        active && self.scope == scope && monotonic.isFinite && monotonic >= started &&
            monotonic - started < Self.lifetime && attempts < Self.limit &&
            (lastAttempt.map { monotonic >= $0 } ?? true)
    }

    /// The caller verifies the cache freshness before admission. Duplicate,
    /// older and too-rapid snapshots never schedule a later retry.
    package mutating func admit(fetched: Date, scope: Scope, active: Bool,
                                 monotonic: TimeInterval) -> Bool {
        guard current(scope: scope, active: active, monotonic: monotonic),
              fetched.timeIntervalSince1970.isFinite, fetched > lastSeen else { return false }
        lastSeen = fetched
        guard lastAttempt.map({ monotonic - $0 >= Self.minimumSpacing }) ?? true else { return false }
        lastAttempt = monotonic; attempts += 1
        return true
    }
}
