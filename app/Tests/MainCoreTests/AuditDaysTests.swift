import Foundation
import MainDomain
import Testing
@testable import MainCore

struct AuditDaysTests {
    // Move the application clock, never the system clock. Exercise real approval,
    // revalidation and history on each change. IPC uses wall time in the next test.
    @Test func threeSuccessiveDaysWithMissedStudyAndChangedDeadline() throws {
        let f = Examples()
        var now = f.now, chat = Conversation(), state = try f.snapshot([])
        @discardableResult func apply(_ op: Mutation) throws -> Record {
            let before = state.cursor
            let preview = try PolicyEngine.review(op, snapshot: state, grants: Grants(), now: now)
            #expect(state.cursor == before)
            let signed = try Approved(preview, key: f.keys.service)
            try PolicyEngine.apply(signed, to: &state, grants: Grants(), key: f.keys.service, now: now)
            let row = try #require(state.record(op.target))
            #expect(row.current == op.data && row.revision == op.expected + 1 && state.cursor == before + 1)
            chat.committed(row, confidential: false, now: now)
            return row
        }
        @discardableResult func say(_ text: String) throws -> Record {
            guard case .propose(let op) = chat.interpret(text, records: state.records, now: now) else {
                Issue.record("Missing proposal for \(text)")
                throw DomainError.invalid
            }
            return try apply(op)
        }
        func plan() -> Agenda { Planner.plan(state.records, date: now, days: 3, now: now) }
        func finish(_ row: Record) throws {
            var data = try #require(row.current)
            data.done = true
            try apply(.init(.editTask, data: data, existing: row))
        }

        try say("Я свободен с 09:00 до 21:00, перерыв 15 минут")
        let lesson = try say("Завтра с 10:00 до 11:30 обязательная пара по физике, дорога 15 минут")
        let course = try say("По физике: тест 7 вес 40%, экзамен 9 вес 60%, порог 9, округление до целого, дедлайн завтра в 18:00")
        let study = try say("Выдели 45 минут на подготовку")
        try say("Нашёл стажировку Север, стек Swift, SQL, формат удалённо, приоритет высокий")
        let interview = try say("Меня пригласили на интервью")
        let career = try say("Выдели 30 минут на подготовку")
        guard case .reply = chat.interpret("Вернулся с борьбы", records: state.records, now: now)
        else { throw DomainError.invalid }
        let journal = try say("90 минут, отрабатывали проход в ноги, позиция стойка, получилось пройти, сложно удержать захват, нагрузка 8, восстановление 3")
        let sport = try say("Выдели 30 минут на борьбу завтра")
        let extra = try apply(.init(.createTask, data: f.task("Разобрать конспект", 25)))
        #expect(study.current?.booking?.related == course.id && career.current?.booking?.related == interview.id)
        #expect(sport.current?.booking?.related == journal.id && sport.current?.sensitivity == .sensitive)
        let first = plan()
        #expect(first.notices.contains { $0.contains("низкое восстановление") })
        let today = first.items.filter { ($0.booking.start ?? .distantFuture) < f.at(24) }
        try #require(today.map(\.id) == [study.id, career.id])
        #expect(today[0].reason.contains("ниже заданного порога"))
        #expect(first.items.contains { $0.id == extra.id && ($0.booking.start ?? .distantPast) >= f.at(24) })
        let missed = try apply(today[0].mutation())
        let booked = try apply(today[1].mutation())
        now = f.at(18)
        try finish(booked)
        #expect(Planner.eveningSummary(state.records, now: now).movable?.id == missed.id)

        now = f.at(32) // Day 2, 08:00 Moscow
        let staleMove = try #require(plan().items.first { $0.id == missed.id })
        let staleCard = try PolicyEngine.review(staleMove.mutation(), snapshot: state, grants: Grants(), now: now)
        let corrected = try say("По физике за тест получил 9")
        #expect(corrected.id == course.id && corrected.current?.course?.result.risk == false)
        let newDate = try say("Дедлайн завтра в 17:00")
        #expect(newDate.id == course.id && newDate.current?.course?.deadline == f.at(65))
        #expect(newDate.history.first?.data.course?.result.grade == 8 && newDate.current?.course?.result.grade == 9)
        #expect(throws: DomainError.conflict) {
            try PolicyEngine.apply(Approved(staleCard, key: f.keys.service), to: &state,
                                   grants: Grants(), key: f.keys.service, now: now)
        }
        #expect(state.record(missed.id) == missed)
        #expect(!plan().items.contains { $0.id == missed.id || $0.id == career.id })
        #expect(plan().notices.contains { $0.contains("дедлайн") })
        now = f.at(35, 30)
        try finish(lesson)
        let noon = try #require(plan().items.first { $0.id == sport.id })
        #expect(noon.booking.start == f.at(36))
        #expect(!plan().notices.contains { $0.contains("низкое восстановление") })
        let workout = try apply(noon.mutation())
        now = f.at(37)
        try finish(workout)
        #expect(Planner.evening(state.records, now: now).contains("Борьба"))

        now = f.at(56) // Day 3, 08:00 Moscow
        var reconciled = try #require(missed.current)
        reconciled.booking?.start = nil
        reconciled.due = newDate.current?.course?.deadline
        try apply(.init(.editTask, data: reconciled, existing: missed, origin: .editor))
        let retry = try #require(plan().items.first { $0.id == missed.id })
        #expect(!retry.reason.contains("ниже заданного порога"))
        #expect(retry.booking.relatedRevision == newDate.revision && (retry.booking.end ?? .distantFuture) <= f.at(65))
        let rescheduled = try apply(retry.mutation())
        now = f.at(66)
        try finish(rescheduled)
        #expect(Planner.evening(state.records, now: now).contains("Физика"))
        #expect(!Planner.evening(state.records, now: now).contains("Борьба"))
        #expect(state.record(lesson.id)?.current?.booking == lesson.current?.booking)
    }

    @MainActor @Test func anotherReplicaClosesJobBeforeConfirmation() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let a = try lab.workspace(lab.server()), b = try lab.workspace(lab.server(), client: "B")
        await a.sync()
        var job = Draft.entry(.job, title: "Синтетическая вакансия")
        job.vacancy?.stage = .interview
        try await a.confirm(a.propose(.init(.remember, data: job)))
        let vacancy = try #require(a.records.first)
        let prep = try Modules.preparation(vacancy, minutes: 45, records: a.records)
        try await a.confirm(a.propose(.init(.createTask, data: prep)))
        await b.sync()
        let suggestion = try #require(Planner.plan(a.records, date: Schedule.day(Date(), plus: 1)).items.first)
        let pending = try a.propose(suggestion.mutation())
        job.vacancy?.stage = .closed
        try await b.confirm(b.propose(.init(.revise, data: job, existing: vacancy)))
        do {
            _ = try await a.confirm(pending)
            Issue.record("Accepted a stale interview proposal")
        } catch { #expect(error as? DomainError == .conflict) }
        await b.sync()
        #expect(b.record(suggestion.id)?.current?.booking?.start == nil)
        #expect(a.queue.first?.issue == .conflict)
        if let item = a.queue.first { try await a.discard(item.id) }
        #expect(a.queue.isEmpty && a.cursor == b.cursor && a.record(suggestion.id) == b.record(suggestion.id))
        #expect(Planner.plan(a.records, date: Schedule.day(Date(), plus: 1)).items.isEmpty)
        await a.offline()
        await b.offline()
    }

    @Test func preparationRequiresTheCurrentOwnersExactSource() throws {
        let f = Examples()
        let state = try f.snapshot([Draft.entry(.job, title: "Тестовая стажировка")])
        let source = try #require(state.records.first)
        let other = Examples()
        var foreignState = try other.snapshot([])
        let copy = Mutation(.remember, data: source.current, target: source.id)
        let preview = try PolicyEngine.review(copy, snapshot: foreignState, grants: Grants(), now: f.now)
        try PolicyEngine.apply(Approved(preview, key: other.keys.service), to: &foreignState,
                               grants: Grants(), key: other.keys.service, now: f.now)
        let foreign = try #require(foreignState.record(source.id))
        var changed = source
        changed.clearRestoredPermissions()
        for invalid in [foreign, changed] {
            #expect(throws: DomainError.missing) {
                try Modules.preparation(invalid, minutes: 20, records: state.records)
            }
        }
        let valid = try Modules.preparation(source, minutes: 20, records: state.records)
        #expect(valid.booking?.related == source.id && valid.booking?.relatedRevision == source.revision)
    }

    @Test func fixedBlocksAndPermissionRevocation() throws {
        let f = Examples()
        var lesson = f.task("Семинар", 60, at: f.at(10), type: .fixed)
        lesson.booking?.travel = 20
        var state = try f.snapshot([lesson])
        let original = state.records[0]
        var noTravel = lesson
        noTravel.booking?.travel = 0
        #expect(throws: DomainError.fixed) {
            try PolicyEngine.review(.init(.editTask, data: noTravel, existing: original), snapshot: state,
                                    grants: Grants(), now: f.now)
        }
        lesson.done = true
        #expect(throws: DomainError.fixed) { try f.snapshot([lesson]) }
        let op = Mutation(.editTask, data: lesson, existing: original)
        let card = try PolicyEngine.review(op, snapshot: state, grants: Grants(), now: f.at(11))
        let proof = try Approved(card, key: f.keys.service)
        var restricted = Grants()
        restricted.blockedWrites.insert(lesson.category)
        for grants in [Grants(tasks: false), restricted] {
            #expect(throws: DomainError.forbidden) {
                try PolicyEngine.apply(proof, to: &state, grants: grants, key: f.keys.service, now: f.at(11))
            }
        }
        #expect(state.records == [original])
        try PolicyEngine.apply(proof, to: &state, grants: Grants(), key: f.keys.service, now: f.at(11))
        let immediate = f.task("Разбор", 30, at: f.at(11, 25))
        #expect(throws: DomainError.collision) {
            try PolicyEngine.review(.init(.createTask, data: immediate), snapshot: state, grants: Grants(), now: f.at(11))
        }
    }
}
