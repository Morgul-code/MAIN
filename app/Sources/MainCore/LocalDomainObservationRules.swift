import Foundation

/// Deterministic local rules, no model, health inference, external source or
/// free text. Nil dates are unknown rather than overdue/missing activity.
package enum LocalDomainObservationRules {
    package enum DeadlineBand: String, Sendable { case unknown, later, near, overdue }
    package static func deadlineBand(_ due: Date?, now: Date) -> DeadlineBand {
        guard let due, ObservationEvent.validDate(due), ObservationEvent.validDate(now) else { return .unknown }
        let seconds = due.timeIntervalSince(now)
        return seconds <= 0 ? .overdue : seconds <= 86_400 ? .near : .later
    }
    /// A factual gap in the *available local diary*, not proof of inactivity,
    /// missed exercise, health/recovery state or required workout frequency.
    package static func recordedDiaryGap(lastRecorded: Date?, now: Date) -> Bool {
        guard let lastRecorded, ObservationEvent.validDate(lastRecorded), ObservationEvent.validDate(now),
              lastRecorded <= now else { return false }
        return now.timeIntervalSince(lastRecorded) >= 7 * 86_400
    }
}
