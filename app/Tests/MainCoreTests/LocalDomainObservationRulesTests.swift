import Foundation
import Testing
@testable import MainCore

struct LocalDomainObservationRulesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func unknownDatesNeverBecomeDeadlineOrTrainingSignals() {
        #expect(LocalDomainObservationRules.deadlineBand(nil, now: now) == .unknown)
        #expect(LocalDomainObservationRules.deadlineBand(now.addingTimeInterval(86_401), now: now) == .later)
        #expect(LocalDomainObservationRules.deadlineBand(now.addingTimeInterval(86_400), now: now) == .near)
        #expect(LocalDomainObservationRules.deadlineBand(now, now: now) == .overdue)
        #expect(!LocalDomainObservationRules.recordedDiaryGap(lastRecorded: nil, now: now))
        #expect(!LocalDomainObservationRules.recordedDiaryGap(lastRecorded: now.addingTimeInterval(60), now: now))
        #expect(!LocalDomainObservationRules.recordedDiaryGap(lastRecorded: now.addingTimeInterval(-7 * 86_400 + 1), now: now))
        #expect(LocalDomainObservationRules.recordedDiaryGap(lastRecorded: now.addingTimeInterval(-7 * 86_400), now: now))
    }

    @Test func gradeRiskTrainingDiaryGapGoalReviewRemainDeterministic() {
        let university = ObservationScope(source: .university, id: UUID())
        let training = ObservationScope(source: .training, id: UUID())
        let goals = ObservationScope(source: .goals, id: UUID())
        let risk = ObservationEvent(id: UUID(), scope: university, subject: UUID(),
            kind: .courseThresholdRisk, observedAt: now, priority: .important)
        let diary = ObservationEvent(id: UUID(), scope: training, subject: UUID(),
            kind: .trainingDiaryGap, observedAt: now, priority: .important)
        let review = ObservationEvent(id: UUID(), scope: goals, subject: UUID(),
            kind: .goalReview, observedAt: now, dueAt: now, relatedGoal: true)
        let routine = ObservationEvent(id: UUID(), scope: university, subject: UUID(),
            kind: .courseChanged, observedAt: now)
        let result = AttentionEngine().evaluate([risk, diary, review, routine], now: now)
        #expect(result.groups.count == 4)
        #expect(result.groups.contains { $0.reasons.contains(.localGradeBelowThreshold) && $0.level == .review })
        #expect(result.groups.contains { $0.reasons.contains(.trainingDiaryGap) && $0.level == .review })
        #expect(result.groups.contains { $0.reasons.contains(.goalReviewDue) && $0.reasons.contains(.overdue) })
        #expect(result.groups.contains { $0.eventIDs == [routine.id] && $0.level == .routine })
        #expect(ObservationThoughtPlanner.requests(result).isEmpty)
    }
}
