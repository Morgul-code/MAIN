import Foundation
import MainDomain
import Testing
@testable import MainCore

struct WeekReviewTests {
    private let owner = UUID()
    private let now = Schedule.day(Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12*3600)
    private func offset(_ days: Int) -> Date { now.addingTimeInterval(Double(days)*86400) }

    // Encode an explicit synthetic version history through the actual Codable
    // value boundary, avoiding the native signing store on portable tests.
    private struct FixtureVersion: Encodable {
        let number: Int
        let saved: Date
        let origin = Origin.editor
        let data: Draft
    }
    private struct FixtureRecord: Encodable {
        let id = UUID()
        let owner: UUID
        let created: Date
        let updated: Date
        let revision: Int
        let cursor = 1
        let history: [FixtureVersion]
    }
    private func row(_ versions: [(Draft, Date)], owner: UUID? = nil) throws -> Record {
        let history = versions.enumerated().map { FixtureVersion(number: $0.offset + 1, saved: $0.element.1, data: $0.element.0) }
        let payload = FixtureRecord(owner: owner ?? self.owner, created: versions[0].1,
                                    updated: versions.last!.1, revision: versions.count, history: history)
        return try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(payload))
    }
    private func task(_ title: String, due: Date? = nil) -> Draft {
        var d = Draft(title, kind: .task); d.due = due; return d
    }
    private func report(_ rows: [Record], grants: Grants = Grants(), queued: Set<UUID> = [],
                        connected: Bool = true, shield: Bool = false) -> WeekReview {
        .make(rows, owner: owner, grants: grants, queued: queued, connected: connected, confidential: shield, now: now)
    }

    @Test func totalsAndDeadlinesAreCalculatedNotGuessed() throws {
        var done = task("Готово"); done.done = true
        var old = task("Давно"); old.done = true
        var course = Draft.entry(.course, title: "Синтетический предмет")
        course.course?.parts = [GradePart("Экзамен", "4", "100")]
        course.course?.threshold = "6"; course.course?.rounding = .whole
        course.course?.deadline = offset(3)
        let unknown = Draft.entry(.course, title: "Неясный предмет")
        var career = Draft.entry(.job, title: "Интервью"); career.vacancy?.stage = .interview; career.vacancy?.deadline = offset(2)
        var closed = Draft.entry(.job, title: "Закрыта"); closed.vacancy?.stage = .closed; closed.vacancy?.deadline = offset(-1)
        var sport = Draft.entry(.workout, title: "Тренировка"); sport.training?.minutes = 90; sport.observed = offset(-2)
        var sportUnknown = Draft.entry(.workout, title: "Без времени"); sportUnknown.training?.load = 4; sportUnknown.observed = offset(-1)
        var futureSport = sport; futureSport.observed = offset(1)
        let rows = try [row([(task("Готово"),offset(-8)),(done,offset(-1)),(done,now)]),
                        row([(task("Давно"),offset(-12)),(old,offset(-7)),(old,now)]),
                        row([(task("Просрочена",due:offset(-1)),now)]),
                        row([(task("Срок сегодня",due:now),now)]),
                        row([(task("Срок вне окна",due:Schedule.day(now,plus:7)),now)]),
                        row([(course,now)]),row([(unknown,now)]),row([(career,now)]),row([(closed,now)]),
                        row([(sport,now)]),row([(sportUnknown,now)]),row([(futureSport,now)])]
        let result = report(rows)
        #expect(result.completed == 1 && result.open == 3)
        #expect(result.overdue == 1 && result.nextDeadlines == 3)
        #expect(result.unplanned == 3 && result.unknownDuration == 3)
        #expect(result.studyAtRisk == 1 && result.gradeUnknown == 1)
        #expect(result.careerActive == 1 && result.interviews == 1)
        #expect(result.trainings == 2 && result.recordedTrainingMinutes == 90 && result.trainingWithoutDuration == 1)
        #expect(result.alerts.count == 4 && result.alerts.first?.record.current?.text == "Просрочена")
        #expect(result.alerts.filter { $0.record.current?.text == "Синтетический предмет" }.count == 1)
        #expect(!result.text.contains("Закрыта"))
        #expect(result.text.contains("Ничего не изменено"))
    }

    @Test func reopeningAndCompletionVersionBoundaries() throws {
        let t = task("Повторная задача")
        var done = t; done.done = true
        let reopened = try row([(t,offset(-10)),(done,offset(-8)),(t,offset(-6)),(done,now)])
        let future = try row([(t,offset(-1)),(done,offset(1))])
        let justOpened = try row([(t,offset(-3)),(done,offset(-2)),(t,now)])
        let report = report([reopened,future,justOpened])
        #expect(report.completed == 1 && report.open == 1)
    }

    @Test func scopeIsConservativeAndDoesNotExposeExcludedTitles() throws {
        var hidden = task("НЕ ПОКАЗЫВАТЬ"); hidden.category = .career; hidden.due = offset(-1)
        var device = task("Локальная запись"); device.sensitivity = .device; device.due = offset(-1)
        let normal = try row([(hidden,now)])
        let local = try row([(device,now)])
        let pending = try row([(task("НЕ ПОКАЗЫВАТЬ ОЧЕРЕДЬ",due:offset(-2)),now)])
        var grants = Grants(); grants.blockedContext = [.career]
        let review = report([normal,local,pending],grants:grants,queued:[pending.id])
        #expect(review.open == 1 && review.omitted == 2 && review.overdue == 1)
        #expect(!review.text.contains("НЕ ПОКАЗЫВАТЬ"))
        #expect(report([normal,local],connected:false).open == 1)
        #expect(report([normal,local],shield:true).open == 1)
        #expect(!report([normal],connected:false).snapshotAvailable)
        let foreign = try row([(task("Чужая задача"), now)], owner: UUID())
        #expect(!report([local,foreign]).snapshotAvailable)
        #expect(!report([local,local]).snapshotAvailable)
        grants.tasks = false
        #expect(report([local],grants:grants).open == 0)
    }

    @Test func staleRelatedSourcesDoNotBecomeAdvice() throws {
        let c = Draft.entry(.course, title: "Источник")
        let source = try row([(c,offset(-1)),(c,now)])
        var child = task("Устаревшая подготовка",due:offset(-1))
        child.category = .education
        child.booking = Booking(45)
        child.booking?.related = source.id
        child.booking?.relatedRevision = 1
        let childRow = try row([(child,now)])
        let review = report([source,childRow])
        #expect(review.omitted == 1 && review.open == 0 && review.alerts.isEmpty)
        #expect(!review.text.contains("Устаревшая подготовка"))
        child.booking?.relatedRevision = source.revision
        let verifiedRow = try row([(child,now)])
        #expect(report([source,verifiedRow]).open == 1)
        #expect(report([source,verifiedRow],queued:[source.id]).open == 0)
    }

    @Test func explicitLocalCommandHasNarrowScope() {
        #expect(WeekReview.isRequest(" /НЕДЕЛЯ "))
        #expect(WeekReview.isRequest("Итоги недели?"))
        #expect(!WeekReview.isRequest("Перенеси задачу на неделю"))
        #expect(!WeekReview.isRequest("Сводка недели и отправь её"))
    }
}
