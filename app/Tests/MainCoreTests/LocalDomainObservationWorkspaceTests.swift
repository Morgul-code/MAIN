import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor DomainObservationOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}

@MainActor struct LocalDomainObservationWorkspaceTests {
    private func add(_ draft: Draft, to workspace: Workspace, now: Date) async throws {
        let approval = try workspace.propose(Mutation(.remember, data: draft), now: now)
        _ = try await workspace.confirm(approval, now: now)
    }

    @Test func typedDomainSourcesSeparatePermissionsAndNoFreeText() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("main-domain-observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys(), server = DomainObservationOffline(), now = Date()
        let space = try Workspace(directory: folder, keys: keys, server: server)

        var course = Draft.entry(.course, title: "fixture-course-title")
        course.sensitivity = .device; course.observed = now
        course.course?.parts = [.init("fixture-component", "4", "100")]
        course.course?.threshold = "5"; course.course?.rounding = .whole
        course.course?.deadline = now.addingTimeInterval(600)
        try await add(course, to: space, now: now)

        var incomplete = Draft.entry(.course, title: "fixture-incomplete-course")
        incomplete.sensitivity = .device; incomplete.observed = now
        incomplete.course?.parts = [.init("fixture-missing-score", "", "100")]
        incomplete.course?.threshold = "5"; incomplete.course?.rounding = .whole
        try await add(incomplete, to: space, now: now)

        var workout = Draft.entry(.workout, title: "fixture-workout")
        workout.sensitivity = .device; workout.observed = now.addingTimeInterval(-8 * 86_400)
        workout.training?.minutes = 53; workout.training?.difficulty = "fixture-training-notes"
        try await add(workout, to: space, now: now)

        var goal = Draft("fixture-learning-goal", kind: .goal)
        goal.category = .education; goal.sensitivity = .device; goal.observed = now
        goal.review = now.addingTimeInterval(600)
        try await add(goal, to: space, now: now)

        var finance = Draft("fixture-financial-goal", kind: .goal)
        finance.category = .finance; finance.sensitivity = .device; finance.observed = now
        finance.review = now.addingTimeInterval(-60)
        try await add(finance, to: space, now: now)

        let before = try await space.domainObservationPage(.university, confidential: false, now: now)
        #expect(before.status.health == .disabled && before.dataAvailable == nil && before.entries.isEmpty)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshDomainObservation(.university, confidential: false, now: now)
        }
        try await space.enableDomainObservation(.university, confidential: false)
        _ = try await space.refreshDomainObservation(.university, confidential: false, now: now)
        let education = try await space.domainObservationPage(.university, confidential: false, now: now)
        #expect(education.entries.filter { $0.event.kind == .courseThresholdRisk }.count == 1)
        #expect(education.attention.groups.contains { $0.reasons.contains(.deadlineNear) })
        let untouched = try await space.domainObservationPage(.training, confidential: false, now: now)
        #expect(untouched.status.health == .disabled && untouched.entries.isEmpty)
        try await space.enableDomainObservation(.training, confidential: false)
        _ = try await space.refreshDomainObservation(.training, confidential: false, now: now)
        let training = try await space.domainObservationPage(.training, confidential: false, now: now)
        #expect(training.entries.count == 2 && training.entries.contains { $0.event.kind == .trainingDiaryGap })
        try await space.enableDomainObservation(.goals, confidential: false)
        _ = try await space.refreshDomainObservation(.goals, confidential: false, now: now)
        let goals = try await space.domainObservationPage(.goals, confidential: false, now: now)
        #expect(goals.entries.count == 2)
        #expect(goals.entries.filter { $0.event.kind == .goalReview }.count == 1)
        let encoded = String(decoding: try JSONEncoder().encode((education.entries + training.entries + goals.entries).map(\.event)), as: UTF8.self)
        #expect(!encoded.contains("fixture-") && !encoded.contains("\"score\":") && !encoded.contains("\"minutes\":"))
        try await space.acknowledgeDomainObservation(Set(education.pending.map { $0.event.id }), page: education, confidential: false, now: now)
        let reopened = try Workspace(directory: folder, keys: keys, server: server)
        let resumed = try await reopened.domainObservationPage(.university, confidential: false, now: now)
        #expect(resumed.pending.isEmpty && resumed.entries.count == education.entries.count)
        var grants = Grants(); grants.blockedContext = [.education]
        try reopened.allow(grants)
        let revoked = try await reopened.domainObservationPage(.university, confidential: false, now: now)
        #expect(!revoked.allowed && revoked.entries.isEmpty)
        let hiddenGoals = try await reopened.domainObservationPage(.goals, confidential: false, now: now)
        #expect(hiddenGoals.entries.isEmpty)
        try await reopened.disableDomainObservation(.training, confidential: false)
        let cleared = try await reopened.domainObservationPage(.training, confidential: false, now: now)
        #expect(cleared.status.health == .disabled && cleared.entries.isEmpty)
        #expect(await server.count() == 0)
    }

    @Test func noTrainingDataDoesNotGenerateAbsenceOrHealthSignal() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent("main-domain-empty-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = DomainObservationOffline()
        let space = try Workspace(directory: dir, keys: ProfileKeys(), server: server)
        try await space.enableDomainObservation(.training, confidential: false)
        let page = try await space.domainObservationPage(.training, confidential: false)
        #expect(page.dataAvailable == false && page.entries.isEmpty && page.attention.groups.isEmpty)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshDomainObservation(.training, confidential: false)
        }
        #expect(await server.count() == 0)
    }
}
