import Foundation

/// Owner-selected coarse category, never derived from app name, window title,
/// file, input event, screen, microphone, or other OS activity.
package enum WorkActivityCategory: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case development, study, planning, communication, reading, other
    package var id: String { rawValue }
}

package struct WorkActivityBucket: Codable, Equatable, Sendable {
    package let category: WorkActivityCategory
    package let minutes: Int
    package init(category: WorkActivityCategory, minutes: Int) {
        self.category = category; self.minutes = minutes
    }
}

/// At most one bounded session, aggregate full minutes only. No raw segment
/// times, chronological activity sequence, app identifiers, or content.
package struct WorkActivityDigest: Codable, Equatable, Sendable {
    package let buckets: [WorkActivityBucket]
    package var totalMinutes: Int { buckets.reduce(0) { $0 + $1.minutes } }
    package var valid: Bool {
        guard !buckets.isEmpty, buckets.count <= WorkActivityCategory.allCases.count,
              Set(buckets.map(\.category)).count == buckets.count,
              buckets.allSatisfy({ (1...30).contains($0.minutes) }),
              buckets.map(\.category.rawValue) == buckets.map(\.category.rawValue).sorted() else { return false }
        return totalMinutes <= 30
    }
    package init?(buckets: [WorkActivityBucket]) {
        self.buckets = buckets.sorted { $0.category.rawValue < $1.category.rawValue }
        guard valid else { return nil }
    }
}

/// Pure monotonic foreground timer. Only an explicit user selection changes
/// the category; no NSWorkspace or any other OS observation. A scene/window
/// or permission loss must call discard(), not finish().
package struct ManualWorkActivity: Equatable, Sendable {
    package enum State: Equatable, Sendable { case idle, active, finished }
    package enum SessionLength: Int, CaseIterable, Identifiable, Sendable {
        case fifteen = 15, thirty = 30
        package var id: Int { rawValue }
        package var seconds: TimeInterval { TimeInterval(rawValue * 60) }
    }
    package static let maximumSeconds: TimeInterval = 30 * 60
    package private(set) var state: State = .idle
    package private(set) var category: WorkActivityCategory?
    private var capSeconds = ManualWorkActivity.maximumSeconds
    private var start: TimeInterval?
    private var last: TimeInterval?
    private var totals: [WorkActivityCategory: TimeInterval] = [:]
    package private(set) var digest: WorkActivityDigest?

    package init() {}
    package mutating func begin(at time: TimeInterval, category: WorkActivityCategory,
                                length: SessionLength = .thirty) {
        guard state != .active, time.isFinite, time >= 0 else { return }
        self.category = category; capSeconds = length.seconds; start = time; last = time
        totals = [:]; digest = nil; state = .active
    }

    /// Changing category also advances the previous selected bucket. If the
    /// cap has elapsed, settle at exactly the cap and finish immediately.
    package mutating func select(_ category: WorkActivityCategory, at time: TimeInterval) {
        guard advance(to: time) else { return }
        self.category = category
    }

    package mutating func finish(at time: TimeInterval) {
        guard state == .active else { return }
        if advance(to: time) { finalize() }
    }

    /// Called on close, permission/profile/scene loss or invalid clock.
    /// No digest survives the abandoned session.
    package mutating func discard() {
        state = .idle; category = nil; start = nil; last = nil; totals.removeAll(); digest = nil
        capSeconds = Self.maximumSeconds
    }

    package func remaining(at time: TimeInterval) -> TimeInterval {
        guard state == .active, let start, time.isFinite, time >= start else { return 0 }
        return max(0, capSeconds - (time - start))
    }

    @discardableResult private mutating func advance(to time: TimeInterval) -> Bool {
        guard state == .active else { return false }
        guard let start, let last, let category, time.isFinite, time >= last, time >= start else { discard(); return false }
        let end = min(time, start + capSeconds)
        totals[category, default: 0] += end - last
        self.last = end
        if time >= start + capSeconds { finalize(); return false }
        return true
    }

    private mutating func finalize() {
        // Round down per category; never fabricate partial minutes or infer
        // productivity from elapsed time. The sum cannot exceed the cap.
        let buckets = totals.compactMap { category, seconds -> WorkActivityBucket? in
            let minutes = Int(seconds / 60)
            return minutes > 0 ? .init(category: category, minutes: minutes) : nil
        }
        digest = WorkActivityDigest(buckets: buckets)
        state = .finished; category = nil; start = nil; last = nil; totals.removeAll()
    }
}
