import Foundation
import MainDomain
import Testing
@testable import MainCore

struct Examples {
    let keys = ProfileKeys()
    let day = Schedule.day(Date().addingTimeInterval(86400))
    var now: Date { at(8) }
    func at(_ h: Int, _ m: Int = 0) -> Date { day.addingTimeInterval(Double(h * 60 + m) * 60) }
    func task(_ title: String, _ minutes: Int, at: Date? = nil, type: BlockType = .flexible) -> Draft {
        var d = Draft(title, kind: .task)
        d.booking = Booking(minutes, start: at, type: type)
        return d
    }
    func snapshot(_ entries: [Draft]) throws -> Snapshot {
        var state = Snapshot(owner: keys.owner)
        for draft in entries { try append(draft, to: &state) }
        return state
    }
    func append(_ draft: Draft, to state: inout Snapshot) throws {
        let mutation = Mutation(draft.isTask ? .createTask : .remember, data: draft)
        let approval = try PolicyEngine.review(mutation, snapshot: state, grants: Grants(), now: now)
        try PolicyEngine.apply(Approved(approval, key: keys.service), to: &state, grants: Grants(), key: keys.service, now: now)
    }
}

struct PlanningTests {
    @Test func hardEventsTravelBuffersAndPriority() throws {
        let f = Examples()
        var lesson = f.task("Пара", 90, at: f.at(9), type: .fixed)
        lesson.booking?.travel = 30
        var urgent = f.task("Проект", 45)
        urgent.due = f.at(12)
        let rest = f.task("Обед", 60, at: f.at(12, 15), type: .rest)
        let tasks = try f.snapshot([lesson, rest, f.task("Письмо", 45), urgent])
        let plan = Planner.plan(tasks.records, date: f.day, now: f.now)
        #expect(plan.items.map { $0.record.current?.text } == ["Пара","Проект","Обед","Письмо"])
        #expect(plan.items[1].booking.start == f.at(11, 15))
        #expect(plan.items.last?.booking.start == f.at(13, 30))
        #expect(plan.items[1].reason.contains("срок"))
        #expect(throws: DomainError.fixed) { try plan.items[0].mutation() }
        let proposal = try plan.items[1].mutation()
        _ = try PolicyEngine.review(proposal, snapshot: tasks, grants: Grants(), now: f.now)
        var change = lesson
        change.booking?.start = f.at(17)
        let move = Mutation(.editTask, data: change, existing: tasks.records[0])
        #expect(throws: DomainError.fixed) { try PolicyEngine.review(move, snapshot: tasks, grants: Grants(), now: f.now) }
    }

    @Test func adaptiveWeekAndUnknownDuration() throws {
        let f = Examples()
        var settings = Draft("День", kind: .rules)
        settings.category = .routine
        settings.localContext = false
        var policy = DayRules()
        policy.maximum = 1
        policy.until = 12 * 60
        policy.focus = .career
        settings.rules = policy
        var vacancy = f.task("Стажировка", 30)
        vacancy.category = .career
        let rows = try f.snapshot([settings, f.task("Чтение", 45), vacancy, Draft("Оценить", kind: .task)]).records
        let result = Planner.plan(rows, date: f.day, days: 7, now: f.now)
        #expect(result.items.first?.record.current?.text == "Стажировка")
        #expect(result.items.last?.booking.start == f.at(33))
        #expect(result.notices.first?.contains("Сколько минут") == true)
        let short = Planner.plan(rows, date: f.day, now: f.at(11, 45))
        #expect(short.items.isEmpty && short.notices.count == 3)
    }

    @Test func agendaDatesAndTruncatedListsAreExplicit() throws {
        let f = Examples()
        let overnight = f.task("Дежурство", 120, at: f.at(-1), type: .fixed)
        let nightRows = try f.snapshot([overnight]).records
        let single = Planner.plan(nightRows, date: f.day, now: f.now)
        func label(_ date: Date) -> String { String(Intent.dateText(date).prefix(10)) }
        let expected = label(f.at(-1)) + " 23:00–" + label(f.day) + " 01:00"
        #expect(single.items.count == 1 && single.text.contains(expected))
        #expect(single.text.contains("План дня · " + label(f.day)))
        let week = Planner.plan(nightRows, date: f.day, days: 7, now: f.now)
        #expect(week.text.contains(label(f.at(24 * 6))))
        #expect(week.text.contains(expected))
        #expect(Planner.evening(nightRows, now: f.now).contains("Без отметки о выполнении · Дежурство"))

        let fixed = (0..<40).map { i in
            f.task("Встреча №\(i)", 5, at: f.at(0, i * 20), type: .fixed)
        }
        let unknown = (0..<11).map { Draft("Неоценённая задача №\($0)", kind: .task) }
        let rows = try f.snapshot(fixed + unknown).records
        let large = Planner.plan(rows, date: f.day, now: f.now)
        #expect(large.items.count == 40)
        #expect(large.notices.count == 11)
        #expect(large.text.contains("Показано 35 из 40 блоков"))
        #expect(large.text.contains("Показано 10 из 11 предупреждений"))
        #expect(Planner.evening(rows, now: f.now).contains("ещё 30"))
    }

    @Test func collisionRecheckedAtExecution() throws {
        let f = Examples()
        var state = try f.snapshot([])
        let one = Mutation(.createTask, data: f.task("Пара", 60, at: f.at(11), type: .fixed))
        let two = Mutation(.createTask, data: f.task("Борьба", 60, at: f.at(12, 10)))
        let prepared = try [one, two].map { try Approved(PolicyEngine.review($0, snapshot: state, grants: Grants(), now: f.now), key: f.keys.service) }
        try PolicyEngine.apply(prepared[0], to: &state, grants: Grants(), key: f.keys.service, now: f.now)
        #expect(throws: DomainError.collision) {
            try PolicyEngine.apply(prepared[1], to: &state, grants: Grants(), key: f.keys.service, now: f.now)
        }
        #expect(state.records.count == 1 && state.cursor == 1)
        let late = Mutation(.createTask, data: f.task("Вне окна", 90, at: f.at(20)))
        #expect(throws: DomainError.outside) { try PolicyEngine.review(late, snapshot: state, grants: Grants(), now: f.now) }
    }

    @Test func rescheduleRestartAndEvening() async throws {
        try await runMove()
    }
    @MainActor private func runMove() async throws {
        let f = Examples(), lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try await ws.confirm(ws.propose(Mutation(.createTask, data: f.task("Проверить план", 30, at: f.at(11)))))
        let item = try #require(ws.records.first)
        let result = Planner.plan(ws.records, date: f.at(24), now: f.now, moving: item.id, reason: "Не успел из-за поездки")
        let proposed = try #require(result.items.first)
        try await ws.confirm(ws.propose(proposed.mutation()))
        await ws.offline()
        let next = try lab.workspace(lab.server())
        await next.sync()
        let saved = try #require(next.records.first)
        #expect(saved.history.count == 2 && saved.current?.booking?.start == f.at(33))
        #expect(saved.current?.booking?.reason.contains("поездки") == true)
        var done = try #require(saved.current)
        done.done = true
        try await next.confirm(next.propose(.init(.editTask, data: done, existing: saved)))
        #expect(Planner.evening(next.records).contains("Готово за день · Проверить план"))
        await next.offline()
    }

    @Test func dependenciesWaitForCompletionRejectCyclesAndProtectDeletion() throws {
        let f = Examples()
        var state = try f.snapshot([f.task("Макет", 50), f.task("Проверка", 20), f.task("Чтение", 20)])
        let parent = state.records[0], child = state.records[1]
        var chat = Conversation()
        guard case let .propose(link) = chat.interpret("Поставь Проверка после Макет", records: state.records, now: f.now)
        else { throw DomainError.invalid }
        let grant = Grants()
        func commit(_ op: Mutation, _ target: inout Snapshot) throws {
            let proof = try PolicyEngine.review(op, snapshot: target, grants: grant, now: f.now)
            try PolicyEngine.apply(Approved(proof, key: f.keys.service), to: &target, grants: grant, key: f.keys.service, now: f.now)
        }
        try commit(link, &state)
        let agenda = Planner.plan(state.records, date: f.now, now: f.now)
        #expect(agenda.items.first?.id == parent.id && agenda.items.count == 2)
        #expect(agenda.items.first?.reason.contains("зависят") == true && agenda.notices.first?.contains("Макет") == true)
        var cycle = try #require(parent.current)
        cycle.booking?.after = child.id
        #expect(throws: DomainError.dependency) {
            try PolicyEngine.review(.init(.editTask, data: cycle, existing: parent), snapshot: state, grants: grant)
        }
        #expect(throws: DomainError.dependency) {
            try PolicyEngine.review(.init(.removeTask, existing: parent), snapshot: state, grants: grant)
        }
        var done = try #require(parent.current)
        done.done = true
        try commit(.init(.editTask, data: done, existing: parent), &state)
        let next = Planner.plan(state.records, date: f.now, now: f.now)
        #expect(next.items.contains { $0.id == child.id })
        #expect(next.notices.isEmpty)
    }

    @Test func durableGoalAndTravelBeforeStart() throws {
        let f = Examples()
        var state = try f.snapshot([Draft("Выучить Swift", kind: .goal)])
        var chat = Conversation()
        guard case let .propose(step) = chat.interpret("Выдели 30 минут на цель Выучить Swift", records: state.records, now: f.now)
        else { throw DomainError.invalid }
        let proposal = try PolicyEngine.review(step, snapshot: state, grants: Grants(), now: f.now)
        try PolicyEngine.apply(Approved(proposal, key: f.keys.service), to: &state, grants: Grants(), key: f.keys.service, now: f.now)
        let agenda = Planner.plan(state.records, date: f.now, now: f.now)
        #expect(agenda.items.first?.reason.contains("долгосрочной цели") == true)
        var travel = f.task("Поездка", 45)
        travel.booking?.travel = 40
        let trip = try f.snapshot([travel])
        let first = Planner.plan(trip.records, date: f.now, now: f.at(11, 3)).items.first
        #expect(first?.booking.start == f.at(11, 45))
        travel.booking?.start = f.at(11, 10)
        #expect(throws: DomainError.outside) {
            try PolicyEngine.review(.init(.createTask, data: travel), snapshot: state, grants: Grants(), now: f.at(11, 3))
        }
    }
}
