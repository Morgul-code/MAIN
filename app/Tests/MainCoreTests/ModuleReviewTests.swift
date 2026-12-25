import Foundation
import MainDomain
import Testing
@testable import MainCore

struct ModuleReviewTests {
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
    private func scope(_ rows: [Record], grants: Grants = Grants(), queued: Set<UUID> = [],
                       connected: Bool = true, shield: Bool = false) -> ModuleReviewScope {
        .make(rows, owner: owner, grants: grants, queued: queued, connected: connected,
              confidential: shield, now: now)
    }

    private func job(_ title: String, _ stage: Stage, due: Date? = nil) -> Draft {
        var d = Draft.entry(.job, title: title); d.observed = offset(-1)
        d.vacancy?.stage = stage; d.vacancy?.deadline = due
        return d
    }
    private func skill(_ title: String, confidence: Confidence = .verified) -> Draft {
        var d = Draft(title); d.category = .career; d.topic = "Навык"; d.confidence = confidence
        d.observed = offset(-1)
        return d
    }
    private func sport(_ title: String, date: Date, minutes: Int? = nil,
                       load: Int? = nil, recovery: Int? = nil) -> Draft {
        var d = Draft.entry(.workout, title: title); d.observed = date
        d.training?.minutes = minutes; d.training?.load = load; d.training?.recovery = recovery
        d.training?.techniques = "Синтетическая запись"
        return d
    }

    @Test func careerStagesAndUpcomingDeadlines() throws {
        var application = job("Срок вчера", .preparing, due: offset(-1))
        application.vacancy?.checked = offset(-15)
        var interview = job("Интервью", .interview, due: offset(1))
        interview.vacancy?.checked = offset(-2)
        let closed = job("Закрытая", .closed, due: offset(-8))
        let offer = job("Оффер", .offer, due: offset(3))
        let saved = job("Без срока", .saved)
        let applied = job("Дальний срок", .applied, due: Schedule.day(now, plus: 7))
        let result = CareerReview.make(scope(try [application,interview,closed,offer,saved,applied].map { try row($0) }), now: now)
        #expect(result.active == 4 && result.overdue == 1 && result.dueWithin7 == 1 && result.noDeadline == 1)
        #expect(result.counts.values.reduce(0,+) == 6 && result.positions.count == 4)
        #expect(result.positions.first?.record.current?.text == "Срок вчера")
        #expect(result.positions.dropFirst().first?.stage == .interview && result.notRecentlyChecked == 3)
    }

    @Test func skillMatchingRequiresExplicitCurrentVerifiedAndPermittedRecord() throws {
        var vacancy = job("Позиция", .saved)
        vacancy.vacancy?.stack = "Swift, SQL, SQL, React, JS, Go, Linux"
        let swift = try row(skill("swift"))
        let sql = try row(skill("SQL", confidence: .reported))
        let reactQueued = try row(skill("React"))
        var js = skill("JavaScript")
        js.localContext = false
        var go = skill("Go"); go.review = offset(-1)
        var linux = skill("Linux"); linux.sensitivity = .device
        let rows = try [row(vacancy),swift,sql,reactQueued,row(js),row(go),row(linux)]
        let result = CareerReview.make(scope(rows,queued:[reactQueued.id]),now:now)
        #expect(result.positions.first?.matched == ["Swift"])
        #expect(result.positions.first?.toCheck == ["SQL","React","JS","Go","Linux"])
        var grants = Grants(); grants.blockedContext = [.career]
        let blocked = CareerReview.make(scope(rows,grants:grants),now:now)
        #expect(!blocked.available && blocked.positions.isEmpty)
        grants.memory = false
        #expect(!scope(rows,grants:grants).available)
        #expect(!scope(rows + [swift]).available)
        let foreign = try row(skill("Swift"),owner:UUID())
        #expect(!scope(rows+[foreign]).available)
    }

    @Test func trainingCalendarWindowsAndMissingValues() throws {
        let entries = [sport("сегодня",date:now,minutes:60,load:8,recovery:4),
                       sport("начало недели",date:Schedule.day(now,plus:-6),minutes:nil,load:6),
                       sport("прошлая неделя",date:offset(-7),minutes:40,recovery:6),
                       sport("граница месяца",date:Schedule.day(now,plus:-29),minutes:50,load:9),
                       sport("старше месяца",date:offset(-30),minutes:100),
                       sport("будущая",date:offset(1),minutes:100)]
        let rows = try entries.map { try row($0) }
        let report = TrainingReview.make(scope(rows),now:now)
        #expect(report.week.sessions == 2 && report.week.minutes.total == 60 && report.week.minutes.recorded == 1)
        #expect(report.week.load.average == 7 && report.week.recovery.average == 4 && report.week.recovery.recorded == 1)
        #expect(report.previousWeek.sessions == 1 && report.previousWeek.load.average == nil)
        #expect(report.month.sessions == 4 && report.month.minutes.total == 150 && report.month.minutes.recorded == 3)
        #expect(report.days.map(\.sessions) == [1,0,0,0,0,0,1])
        #expect(report.recent.count == 4)
    }

    @Test func localCommandsDoNotClaimExternalStateOrRevealExcludedData() throws {
        #expect(ModuleReviewQuery.match(" /КАРЬЕРА ") != nil)
        #expect(ModuleReviewQuery.match("/тренировки") != nil)
        #expect(ModuleReviewQuery.match("Отправь /карьера") == nil)
        let hidden = try row(job("Не выводить вакансию",.saved))
        let visible = try row(sport("Не выводить название",date:now,load:7))
        let limited = scope([hidden,visible],queued:[hidden.id])
        let career = ModuleReviewQuery.career.text(limited,now:now)
        #expect(!career.contains("Не выводить вакансию"))
        let training = ModuleReviewQuery.training.text(limited,now:now)
        #expect(!training.contains("Не выводить название") && training.contains("0/1"))
        #expect(ModuleReviewQuery.career.text(scope([hidden],connected:false),now:now).contains("недоступна"))
    }

    @Test func offlineShieldQueueAndEmptyAvailability() throws {
        var local = sport("Локальная",date:now,minutes:35); local.sensitivity = .device
        let device = try row(local)
        let remote = try row(sport("Не локальная",date:now,minutes:90))
        let vacancy = try row(job("Вакансия",.saved))
        let rows = [device,remote,vacancy]
        let offline = scope(rows,connected:false)
        #expect(TrainingReview.make(offline,now:now).week.minutes.total == 35)
        #expect(!CareerReview.make(offline,now:now).available)
        #expect(TrainingReview.make(scope(rows,shield:true),now:now).week.sessions == 1)
        #expect(TrainingReview.make(scope(rows,queued:[device.id]),now:now).week.minutes.total == 90)
        var grants = Grants(); grants.blockedContext = [.sport]
        #expect(!TrainingReview.make(scope(rows,grants:grants),now:now).available)
        #expect(TrainingReview.make(scope([]),now:now).available)
        #expect(TrainingReview.make(scope([]),now:now).week.recovery.average == nil)
    }
}
