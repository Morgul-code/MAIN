import Foundation
import MainDomain
import Testing
@testable import MainCore

struct GoalReviewTests {
    private let owner = UUID()
    private let now = Schedule.day(Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12*3600)
    private func offset(_ days: Int) -> Date { now.addingTimeInterval(Double(days)*86400) }

    private struct VersionFixture: Encodable {
        let number: Int
        let saved: Date
        let origin = Origin.editor
        let data: Draft
    }
    private struct RowFixture: Encodable {
        let id = UUID()
        let owner: UUID
        let created: Date
        let updated: Date
        let revision: Int
        let cursor = 1
        let history: [VersionFixture]
    }
    private func row(_ draft: Draft, revision: Int = 1, owner: UUID? = nil) throws -> Record {
        try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(RowFixture(
            owner: owner ?? self.owner, created: now, updated: now, revision: revision,
            history: [VersionFixture(number: revision, saved: now, data: draft)])))
    }
    private func goal(_ title: String, review: Date? = nil) -> Draft {
        var d = Draft(title,kind:.goal); d.category = .projects; d.observed = offset(-2); d.review = review
        return d
    }
    private func task(_ title: String, goal: Record, revision: Int? = nil, done: Bool = false,
                      due: Date? = nil, after: UUID? = nil, start: Date? = nil) -> Draft {
        var d = Draft(title,kind:.task); d.category = .projects; d.observed = offset(-1)
        d.done = done; d.due = due
        var b = Booking(45,start:start)
        b.related = goal.id; b.relatedRevision = revision ?? goal.revision; b.after = after
        d.booking = b
        return d
    }
    private func review(_ rows: [Record], grants: Grants = Grants(), queued: Set<UUID> = [],
                        connected: Bool = true, shield: Bool = false) -> GoalReview {
        .make(rows, owner: owner, grants: grants, queued: queued, connected: connected,
              confidential: shield, now: now)
    }

    @Test func onlyCurrentLinkedStepsCountAndBlockedDependencyIsConservative() throws {
        let source = try row(goal("Проект"),revision:2)
        let done = try row(task("Готовый шаг",goal:source,done:true))
        let open = try row(task("Текущий шаг",goal:source,due:offset(-1),after:done.id))
        let blocked = try row(task("Зависимый шаг",goal:source,due:offset(2),after:open.id))
        let unknown = try row(task("Неизвестный предшественник",goal:source,after:UUID()))
        let stale = try row(task("Старое название шага",goal:source,revision:1,done:true))
        let unrelated = try row(Draft("Без связи",kind:.task))
        let result = review([source, done, open, blocked, unknown, stale, unrelated])
        let summary = try #require(result.goals.first)
        #expect(summary.steps.count == 4 && summary.completed == 1 && summary.overdue == 1 && summary.unplanned == 3)
        #expect(summary.staleLinks == 1)
        #expect(summary.steps.first?.id == open.id)
        #expect(summary.steps.filter(\.blocked).count == 2)
        #expect(!result.text.contains("Старое название шага") && !result.text.contains("Без связи"))
        #expect(result.text.contains("Текущий шаг") && result.text.contains("не процент достижения цели"))
    }

    @Test func scopeProtectsGoalsAndRelatedTaskDetails() throws {
        let source = try row(goal("Открытая цель"))
        let child = try row(task("Не показывать имя скрытого шага",goal:source))
        var localGoal = goal("Цель только на Mac"); localGoal.sensitivity = .device
        let device = try row(localGoal)
        var localTask = task("Локальная задача",goal:device); localTask.sensitivity = .device
        let local = try row(localTask)
        let rows = [source,child,device,local]
        #expect(review(rows,connected:false).goals.map(\.id) == [device.id])
        #expect(review(rows,shield:true).goals.map(\.id) == [device.id])
        let pending = review(rows,queued:[child.id])
        #expect(!pending.text.contains("Не показывать имя скрытого шага"))
        var grants = Grants(); grants.tasks = false
        #expect(review(rows,grants:grants).goals.allSatisfy { !$0.stepsAvailable && $0.steps.isEmpty })
        grants.blockedContext = [.projects]
        #expect(review(rows,grants:grants).goals.isEmpty)
        grants.memory = false
        #expect(!review(rows,grants:grants).available)
        #expect(!review(rows+[source]).available)
        #expect(!review(rows+[try row(goal("Чужая"),owner:UUID())]).available)
    }

    @Test func expiredGoalIsShownForReviewNotAsCurrentProgress() throws {
        let source = try row(goal("Пересмотреть",review:offset(-1)))
        let child = try row(task("Скрытый прежний шаг",goal:source,done:true))
        var noContext = goal("Без контекста"); noContext.localContext = false
        let other = try row(noContext)
        let otherChild = try row(task("Не раскрывать",goal:other))
        let result = review([source,child,other,otherChild])
        #expect(result.goals.first?.reviewDue == true)
        #expect(result.goals.allSatisfy { !$0.stepsAvailable && $0.steps.isEmpty })
        #expect(result.text.contains("Нужно пересмотреть") && !result.text.contains("Скрытый прежний шаг") && !result.text.contains("Не раскрывать"))
        #expect(GoalReview.isRequest(" /ЦЕЛИ ") && !GoalReview.isRequest("Измени /цели"))
    }
}
