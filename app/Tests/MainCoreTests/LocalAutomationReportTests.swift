import Foundation
import MainDomain
import Testing
@testable import MainCore

struct LocalAutomationReportTests {
    private let owner = UUID()
    private let now = Date(timeIntervalSince1970: 1_798_268_400) // synthetic date, no real data
    private func at(_ h: Int, _ m: Int = 0) -> Date { Schedule.day(now).addingTimeInterval(Double(h*60+m)*60) }

    private struct FixtureVersion: Encodable {
        let number = 1
        let saved: Date
        let origin = Origin.editor
        let data: Draft
    }
    private struct FixtureRecord: Encodable {
        let id = UUID()
        let owner: UUID
        let created: Date
        let updated: Date
        let revision = 1
        let cursor = 1
        let history: [FixtureVersion]
    }
    private func row(_ value: Draft, owner: UUID? = nil) throws -> Record {
        var draft = value
        draft.observed = at(7)
        let data = FixtureRecord(owner: owner ?? self.owner, created: at(7), updated: at(7),
                                 history: [.init(saved: at(7), data: draft)])
        return try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(data))
    }

    @Test func dailyAndDeadlineSummariesUseAuthorizedRecordsOnlyNoTitles() throws {
        var overdue = Draft("ПРИВАТНЫЙ СИНТЕТИЧЕСКИЙ МАКЕТ", kind: .task)
        overdue.due = at(8); overdue.sensitivity = .device
        var today = Draft("Синтетический отчёт", kind: .task); today.due = at(18); today.sensitivity = .device
        var hidden = Draft("Скрытый синтетический курс", kind: .task)
        hidden.category = .career; hidden.due = at(8); hidden.sensitivity = .device
        let a = try row(overdue), b = try row(today), c = try row(hidden)
        var grants = Grants(); grants.blockedContext = [.career]
        let daily = LocalAutomationReports.calculate(.dailyBrief, visible: [a,b,c], allRows: [a,b,c], owner: owner,
                                                       grants: grants, queued: [], connected: true, now: at(10))
        #expect(daily.status == .completed)
        let text = daily.visibleText(grants: grants, confidential: false)
        #expect(text.contains("Просрочено: 1") && text.contains("Открыто на сегодня: 2"))
        #expect(!text.contains(overdue.text) && !text.contains(today.text) && !text.contains(hidden.text))
        let deadline = LocalAutomationReports.calculate(.deadlines, visible: [a,b], allRows: [a,b,c], owner: owner,
                                                          grants: grants, queued: [b.id], connected: true, now: at(10))
        #expect(deadline.visibleText(grants: grants, confidential: false).contains("Просрочено: 1"))
        #expect(deadline.visibleText(grants: grants, confidential: false).contains("календарных дней: 0"))
        var revoked = grants; revoked.tasks = false
        #expect(daily.visibleText(grants: revoked, confidential: false).contains("скрыта"))
        #expect(daily.visibleText(grants: grants, confidential: true).contains("скрыта"))
        #expect(LocalAutomationReports.calculate(.dailyBrief, visible: [a], allRows: [a], owner: owner,
            grants: revoked, queued: [], connected: true, now: at(10)).status == .permissionDenied)
    }

    @Test func freeWindowUnionIncludesTravelAndPaddingOnlyActualBookings() throws {
        var first = Draft("Синтетическое занятие", kind: .task)
        first.booking = Booking(60, start: at(10))
        first.booking?.travel = 15; first.booking?.returnTravel = 30
        var second = Draft("Синтетическое событие", kind: .task)
        second.booking = Booking(60, start: at(11,30), type: .fixed)
        var future = Draft("Не запланировано", kind: .task); future.booking = Booking(90)
        let rows = try [row(first),row(second),row(future)]
        // Occupied union: 09:45–12:45 (first includes 30 minute return,
        // both have 15 minute spacing). Available segments >= 30 minutes.
        let windows = try #require(LocalAutomationReports.freeWindows(rows, now: at(9)))
        #expect(windows == [.init(from: at(9), until: at(9,45)), .init(from: at(12,45), until: at(21))])
        let result = LocalAutomationReports.calculate(.freeWindows, visible: rows, allRows: rows, owner: owner,
                                                        grants: .init(), queued: [], connected: true, now: at(9))
        #expect(result.status == .completed)
        let text = result.visibleText(grants: .init(), confidential: false)
        #expect(text.contains("09:00–09:45") && text.contains("12:45–21:00") && text.contains("не гарантия"))
        #expect(!text.contains(first.text) && !text.contains(second.text))
        #expect(LocalAutomationReports.calculate(.freeWindows, visible: [], allRows: [], owner: owner,
            grants: .init(), queued: [], connected: false, now: at(9)).status == .unavailable)
    }

    @Test func unknownScopeAndGoalReportContainNoPrivateTitles() throws {
        var goal = Draft("Синтетическая цель", kind: .goal); goal.review = at(8); goal.sensitivity = .device
        let a = try row(goal)
        let result = LocalAutomationReports.calculate(.goals, visible: [a], allRows: [a], owner: owner,
                                                        grants: .init(), queued: [], connected: true, now: at(10))
        #expect(result.status == .completed)
        let text = result.visibleText(grants: .init(), confidential: false)
        #expect(text.contains("Требуют пересмотра: 1") && !text.contains(goal.text))
        let foreign = try row(goal, owner: UUID())
        #expect(LocalAutomationReports.calculate(.goals, visible: [foreign], allRows: [foreign], owner: owner,
            grants: .init(), queued: [], connected: true, now: at(10)).status == .unavailable)
        #expect(LocalAutomationReports.calculate(.goals, visible: [a,a], allRows: [a,a], owner: owner,
            grants: .init(), queued: [], connected: true, now: at(10)).status == .unavailable)
    }
}
