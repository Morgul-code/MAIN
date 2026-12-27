import Foundation

/// A volatile local budget and deterministic schedule. This type has no
/// Task, clock, service, network or model dependency. Host supplies monotonic
/// elapsed seconds and owns cancellation. Disabled is the initial state.
package struct ForegroundObservationSchedule: Equatable, Sendable {
    package enum Health: Equatable, Sendable { case disabled, waiting, running, failed, exhausted }
    package struct Ticket: Equatable, Sendable {
        fileprivate let session: Int
        fileprivate let number: Int
    }
    package static let quiet: TimeInterval = 15
    package static let maximumCoalescence: TimeInterval = 60
    package static let minimumSpacing: TimeInterval = 30
    package static let periodic: TimeInterval = 300
    package static let attemptLimit = 12

    package private(set) var health: Health = .disabled
    package private(set) var attempts = 0
    package private(set) var lastAttempt: TimeInterval?
    package private(set) var lastSuccessful: TimeInterval?
    private var started: TimeInterval?
    private var firstChange: TimeInterval?
    private var lastChange: TimeInterval?
    private var lastTime: TimeInterval?
    private var session = 0
    private var inFlight: Ticket?

    package init() {}
    package var enabled: Bool { health == .waiting || health == .running }
    package var remaining: Int { max(0, Self.attemptLimit - attempts) }

    /// The caller invokes this only after a distinct, explicit opt-in while
    /// the authorized local task dashboard is visible. No persistence.
    package mutating func start(at time: TimeInterval) {
        guard time.isFinite, time >= 0 else { stop(); return }
        guard !enabled else { return }
        session &+= 1
        health = .waiting; attempts = 0; lastAttempt = nil; lastSuccessful = nil
        started = time; lastTime = time; firstChange = time; lastChange = time
        inFlight = nil
    }
    package mutating func stop() {
        session &+= 1; health = .disabled; inFlight = nil
        started = nil; firstChange = nil; lastChange = nil; lastTime = nil
    }

    /// Host task/plan generation changes are coalesced, not polled. Noise
    /// cannot defer a refresh forever or bypass minimum attempt spacing.
    package mutating func changed(at time: TimeInterval) {
        guard enabled, accept(time) else { return }
        if firstChange == nil { firstChange = time }
        lastChange = time
    }

    package var nextDue: TimeInterval? {
        guard health == .waiting, let started, remaining > 0 else { return nil }
        let periodic = (lastAttempt ?? started) + Self.periodic
        let changed: TimeInterval
        if let firstChange, let lastChange {
            changed = min(lastChange + Self.quiet, firstChange + Self.maximumCoalescence)
        } else { changed = periodic }
        let spacing = lastAttempt.map { $0 + Self.minimumSpacing } ?? started
        return max(spacing, min(periodic, changed))
    }

    /// Claim one due attempt, no overlap, no implicit retry. Generation/session
    /// ticket invalidated by stop() even if an old task completes later.
    package mutating func begin(at time: TimeInterval) -> Ticket? {
        guard enabled, accept(time), let nextDue, time >= nextDue, remaining > 0 else { return nil }
        attempts += 1; lastAttempt = time; firstChange = nil; lastChange = nil
        let ticket = Ticket(session: session, number: attempts)
        inFlight = ticket; health = .running
        return ticket
    }
    @discardableResult package mutating func finish(_ ticket: Ticket, at time: TimeInterval, success: Bool) -> Bool {
        guard health == .running, inFlight == ticket, accept(time) else { return false }
        inFlight = nil
        if !success { health = .failed }
        else {
            lastSuccessful = time
            health = remaining > 0 ? .waiting : .exhausted
        }
        return true
    }

    /// Incorrect or regressed time fails closed; the runtime uses
    /// ContinuousClock and therefore never relies on wall-clock adjustment.
    private mutating func accept(_ time: TimeInterval) -> Bool {
        guard time.isFinite, time >= 0, lastTime.map({ time >= $0 }) ?? true else { stop(); return false }
        lastTime = time
        return true
    }
}
