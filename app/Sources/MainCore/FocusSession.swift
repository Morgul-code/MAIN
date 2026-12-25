import Foundation

/// Process-local countdown. ContinuousClock ignores wall-clock adjustments
/// and includes sleep. An elapsed interval is not evidence of work performed.
package struct FocusSession: Sendable {
    package enum State: Equatable, Sendable {
        case idle, running, paused, finished
    }
    package struct Snapshot: Sendable {
        package let state: State
        package let seconds: Int
        package let totalSeconds: Int
        package let taskID: UUID?
        package let taskRevision: Int?
        package var label: String {
            String(format: "%02d:%02d", seconds / 60, seconds % 60)
        }
    }

    private var totalSeconds = 0
    private var elapsed = Duration.zero
    private var began: ContinuousClock.Instant?
    private var taskID: UUID?
    private var revision: Int?

    package init() {}

    private func interval(at now: ContinuousClock.Instant) -> Duration {
        elapsed + (began.map { max(.zero, $0.duration(to: now)) } ?? .zero)
    }

    package func snapshot(at now: ContinuousClock.Instant = ContinuousClock().now) -> Snapshot {
        guard totalSeconds > 0 else {
            return .init(state: .idle, seconds: 0, totalSeconds: 0, taskID: nil, taskRevision: nil)
        }
        let left = max(.zero, .seconds(totalSeconds) - interval(at: now))
        let parts = left.components
        let seconds = Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
        return .init(state: seconds == 0 ? .finished : (began == nil ? .paused : .running),
                     seconds: seconds, totalSeconds: totalSeconds, taskID: taskID, taskRevision: revision)
    }

    @discardableResult
    package mutating func start(minutes: Int, taskID: UUID? = nil, revision: Int? = nil,
                                at now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard (1...180).contains(minutes), snapshot(at: now).state == .idle,
              (taskID == nil) == (revision == nil), revision.map({ $0 > 0 }) ?? true else { return false }
        totalSeconds = minutes * 60
        elapsed = .zero
        began = now
        self.taskID = taskID
        self.revision = revision
        return true
    }

    @discardableResult
    package mutating func pause(at now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard snapshot(at: now).state == .running else { return false }
        elapsed = interval(at: now)
        began = nil
        return true
    }

    @discardableResult
    package mutating func resume(at now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard snapshot(at: now).state == .paused else { return false }
        began = now
        return true
    }

    package mutating func reset() { self = .init() }
}
