import Foundation
import MainDomain
import Testing
@testable import MainCore

struct TaskTriageTests {
    private let owner = UUID()
    private let now = Schedule.day(Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12*3600)
    private func offset(_ days: Int) -> Date { now.addingTimeInterval(Double(days)*86400) }

    private struct VersionFixture: Encodable {
        let number = 1
        let saved: Date
        let origin = Origin.editor
        let data: Draft
    }
    private struct RowFixture: Encodable {
        let id = UUID()
        let owner: UUID
        let created: Date
        let updated: Date
        let revision = 1
        let cursor = 1
        let history: [VersionFixture]
    }
    private func row(_ draft: Draft, owner: UUID? = nil) throws -> Record {
        try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(RowFixture(
            owner: owner ?? self.owner, created: now, updated: now,
            history: [VersionFixture(saved: now, data: draft)])))
    }
    private func task(_ title: String, due: Date? = nil, start: Date? = nil, done: Bool = false) -> Draft {
        var d = Draft(title,kind:.task); d.category = .projects; d.observed = offset(-1)
        d.due = due; d.done = done
        if let start { d.booking = Booking(45,start:start) }
        return d
    }
    private func review(_ rows: [Record], grants: Grants = Grants(), queued: Set<UUID> = [],
                        connected: Bool = true, shield: Bool = false) -> TaskTriage {
        .make(rows, owner: owner, grants: grants, queued: queued, connected: connected,
              confidential: shield, now: now)
    }

    @Test func overdueTodayBoundariesAndUnscheduledSeparation() throws {
        let overdue = try row(task("Вчера",due:offset(-1)))
        let today = try row(task("Срок сегодня",due:now))
        let ongoing = try row(task("Текущий блок",start:now.addingTimeInterval(-15*60)))
        let expiredSlot = try row(task("Прошлое окно",start:now.addingTimeInterval(-120*60)))
        let tomorrow = try row(task("Завтра",due:Schedule.day(now,plus:1),start:offset(1)))
        let done = try row(task("Закрытая",due:offset(-2),done:true))
        let result = review([overdue,today,ongoing,expiredSlot,tomorrow,done])
        #expect(result.items.count == 5 && result.items.first?.id == overdue.id)
        #expect(result.rows(.overdue).map(\.id) == [overdue.id])
        #expect(Set(result.rows(.today).map(\.id)) == [today.id,ongoing.id])
        #expect(Set(result.rows(.unscheduled).map(\.id)) == [today.id,overdue.id])
        #expect(!result.text.contains("Закрытая"))
    }

    @Test func dependencyAndSourceAreExactAndFailClosed() throws {
        let complete = try row(task("Предшественник",done:true))
        var child = task("Шаг"); child.booking = Booking(30); child.booking?.after = complete.id
        let open = try row(child)
        var blocked = task("Зависимость"); blocked.booking = Booking(30); blocked.booking?.after = open.id
        let blockedRow = try row(blocked)
        var goal = Draft("Цель",kind:.goal); goal.category = .projects; goal.observed = offset(-1)
        let parent = try row(goal)
        var linked = task("Связанный шаг"); linked.booking = Booking(30); linked.booking?.related = parent.id
        linked.booking?.relatedRevision = parent.revision + 1
        let stale = try row(linked)
        linked.booking?.relatedRevision = parent.revision
        let valid = try row(linked)
        let rows = [complete,open,blockedRow,parent,stale,valid]
        let all = review(rows)
        #expect(Set(all.rows(.blocked).map(\.id)) == [blockedRow.id,stale.id])
        #expect(all.items.first(where: { $0.id == valid.id })?.staleSource == false)
        #expect(review(rows,queued:[complete.id,parent.id]).rows(.blocked).count == 4)
        var grants = Grants(); grants.memory = false
        #expect(review(rows,grants:grants).items.first(where: { $0.id == valid.id })?.staleSource == true)
    }

    @Test func permissionScopeAndExplicitLocalCommand() throws {
        let normal = try row(task("Не выводить"))
        var device = task("Локальная"); device.sensitivity = .device
        let local = try row(device)
        let rows = [normal,local]
        #expect(review(rows,connected:false).items.map(\.id) == [local.id])
        #expect(review(rows,shield:true).items.map(\.id) == [local.id])
        #expect(!review(rows,queued:[normal.id]).text.contains("Не выводить"))
        var grants = Grants(); grants.tasks = false
        #expect(!review(rows,grants:grants).available)
        #expect(!review(rows+[normal]).available)
        let foreign = try row(task("Чужая"),owner:UUID())
        #expect(!review(rows+[foreign]).available)
        #expect(TaskTriage.isRequest(" /ПРИОРИТЕТЫ ") && !TaskTriage.isRequest("Перенеси /приоритеты"))
    }
}
