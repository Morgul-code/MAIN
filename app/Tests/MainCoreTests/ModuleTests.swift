import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ModuleTests {
    var course: String { "По математике: контрольная 7 вес 40%, экзамен 9 вес 60%, порог 9, округление до целого, дедлайн завтра в 19:00" }
    var job: String { "Нашёл стажировку Орион, стек Swift, SQL, формат удалённо, приоритет высокий, ссылка https://example.invalid/job" }

    private func action(_ line: String, _ records: [Record] = [], at date: Date = Date(), shield: Bool = false) throws -> Mutation {
        var chat = Conversation()
        return try mutation(chat.interpret(line, records: records, now: date, confidential: shield), input: line)
    }
    private func mutation(_ intent: Intent, input: String) throws -> Mutation {
        if case let .propose(op) = intent { return op }
        if case let .reply(s) = intent { Issue.record("Unexpected reply for \(input) · \(s)") }
        else { Issue.record("Routed to chat · \(input)") }
        throw DomainError.invalid
    }
    private func reply(_ line: String, _ records: [Record] = []) throws -> String {
        var chat = Conversation()
        guard case let .reply(text) = chat.interpret(line, records: records) else {
            Issue.record("Expected read or clarification · \(line)")
            throw DomainError.invalid
        }
        return text
    }
    @Test func weightedGradesDoNotInventValues() throws {
        var data = Course()
        data.parts = [GradePart("Тест", "7,5", "50"), GradePart("Практика", "8", "50")]
        #expect(data.result.grade == nil && data.result.message.contains("округлен"))
        data.rounding = .tenths
        #expect(data.result.grade == Decimal(string: "7.8") && data.result.risk == nil)
        data.threshold = "8"
        #expect(data.result.risk == true)
        data.rounding = .whole
        #expect(data.result.grade == 8 && data.result.risk == false)
        data.rounding = .down
        #expect(data.result.grade == 7)
        data.parts[0].percent = ""
        #expect(data.result.grade == nil && data.result.message.contains("вес"))
        data.parts[0].percent = "50"
        data.parts[1].score = ""
        #expect(data.result.grade == nil && data.result.message.contains("балл"))
        data.parts[1].score = "17"
        var draft = Draft.entry(.course, title: "Тестовый курс")
        draft.course = data
        #expect(throws: DomainError.invalid) { try draft.validate() }
        data.parts[1].score = "7"
        data.parts[1].percent = "60"
        draft.course = data
        #expect(throws: DomainError.invalid) { try draft.validate() }
    }

    @Test func studyDialogueEditAndPrepare() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try await ws.confirm(ws.propose(action(course)))
        let row = try #require(ws.records.first)
        let subject = try #require(row.current?.course)
        #expect(subject.result.grade == 8 && subject.result.risk == true && subject.parts.count == 2)
        #expect(try reply("Какая у меня оценка по математике?", ws.records).contains("ниже порога"))
        let prepare = try action("Выдели 45 минут на подготовку по математике", ws.records)
        #expect(prepare.data?.booking?.related == row.id && prepare.data?.due == subject.deadline)
        try await ws.confirm(ws.propose(prepare))
        let agenda = Planner.plan(ws.records, date: Schedule.day(Date(), plus: 1))
        #expect(agenda.items.first?.reason.contains("ниже заданного порога") == true)
        let edit = try action("Исправь оценку по математике за экзамен на 10", ws.records)
        try await ws.confirm(ws.propose(edit))
        #expect(ws.record(row.id)?.current?.course?.result.grade == 9)
        #expect(ws.record(row.id)?.history.first?.data.course?.result.grade == 8)
        await ws.offline()
    }

    @Test func careerDialogueNoExternalAction() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        var skill = Draft("Swift")
        skill.category = .career
        skill.topic = "Навык"
        skill.confidence = .verified
        try await ws.confirm(ws.propose(.init(.remember, data: skill)))
        let vacancy = try action(job)
        try await ws.confirm(ws.propose(vacancy))
        let data = try #require(ws.record(vacancy.target)?.current?.vacancy)
        #expect(data.matches(stack: "Swift SQL", level: "стаж", format: .remote, stage: .saved))
        #expect(!data.matches(stack: "C++", level: "", format: nil, stage: nil))
        #expect(data.url == "https://example.invalid/job" && data.checked == nil)
        #expect(Modules.skillMatch(data, records: ws.records).known == ["Swift"])
        #expect(Modules.skillMatch(data, records: ws.records).check == ["SQL"])
        try await ws.confirm(ws.propose(action("Меня пригласили на собеседование по вакансии Орион", ws.records)))
        try await ws.confirm(ws.propose(action("Подготовь черновик отклика на Орион", ws.records)))
        #expect(try reply("Покажи удалённые вакансии на этапе интервью", ws.records).contains("Орион"))
        #expect(try reply("Покажи офисные вакансии", ws.records).contains("нет подходящих"))
        #expect(try reply("Что по вакансии Орион", ws.records).contains("SQL"))
        let changed = try #require(ws.record(vacancy.target)?.current?.vacancy)
        #expect(changed.stage == .interview && changed.letter.contains("Орион") && changed.letter.contains("использует Swift, SQL") && !changed.letter.contains("владею"))
        #expect(try reply("Отправь отклик на Орион", ws.records).contains("не подключена"))
        #expect(ws.record(vacancy.target)?.history.count == 3)
        await ws.offline()
    }

    @Test func wrestlingFollowUpAndCorrection() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        var chat = Conversation()
        guard case .reply = chat.interpret("Вернулся с борьбы", records: []) else { throw DomainError.invalid }
        let notes = "90 минут, отрабатывали проход в ноги, позиция стойка, получилось пройти, сложно удержать захват, нагрузка 8 из 10, восстановление 3 из 10"
        let add = try mutation(chat.interpret(notes, records: []), input: notes)
        try await ws.confirm(ws.propose(add))
        let session = try #require(ws.record(add.target)?.current)
        #expect(session.sensitivity == .sensitive && !session.localContext && session.training?.minutes == 90)
        #expect(session.training?.techniques == "проход в ноги" && session.training?.positions == "стойка")
        #expect(session.training?.load == 8 && session.training?.recovery == 3)
        #expect(session.training?.difficulty == "удержать захват" && session.training?.success == "пройти")
        #expect(Planner.plan(ws.records, date: Date()).notices.contains { $0.contains("восстановление") })
        #expect(try reply("Что отработать на следующей тренировке?", ws.records).contains("удержать захват"))
        #expect(try reply("Что по борьбе?", ws.records).contains("проход в ноги"))
        let change = try action("В последней тренировке нагрузка 6, восстановление 7", ws.records)
        try await ws.confirm(ws.propose(change))
        #expect(ws.record(add.target)?.current?.training?.load == 6)
        #expect(ws.record(add.target)?.current?.training?.minutes == 90)
        let prep = try action("Выдели 40 минут на борьбу", ws.records)
        #expect(prep.data?.booking?.related == add.target && prep.data?.sensitivity == .sensitive)
        await ws.offline()
    }

    @Test func naturalPlanWithDurationClarification() async throws {
        var chat = Conversation()
        let f = Examples()
        let rules = try action("Я свободен с 10:00 до 20:00, перерыв 20 минут", at: f.now)
        let lesson = try action("Сегодня с 10:00 до 11:30 обязательная пара по физике", at: f.now)
        let input = "Мне нужно проверить проект до завтра в 16:00"
        guard case .reply = chat.interpret(input, records: [], now: f.now) else { throw DomainError.invalid }
        let op = try mutation(chat.interpret("45 минут", records: [], now: f.now), input: input)
        #expect(op.data?.text == "проверить проект" && op.data?.booking?.minutes == 45 && op.data?.due == f.at(40))
        let rows = try f.snapshot([rules.data, lesson.data, op.data].compactMap { $0 }).records
        guard case let .reply(plan) = chat.interpret("Что сегодня делать?", records: rows, now: f.now) else { throw DomainError.invalid }
        #expect(plan.contains("11:50") && plan.contains("проверить проект"))
        let placement = try action("Найди время для проверить проект", rows, at: f.now)
        #expect(placement.data?.booking?.start == f.at(11, 50))
        let relocated = try action("Перенеси проверить проект на завтра в 15:00", rows, at: f.now)
        #expect(relocated.data?.booking?.start == f.at(39))
        let collision = try reply("Завтра с 11:00 до 12:00 обязательная тренировка по борьбе", rows)
        #expect(collision.contains("пара") && collision.contains("борьбе"))
        let future = try action("Мне надо подготовить макет до завтра в 18:00, займёт 30 минут", at: f.now)
        #expect(future.data?.booking?.minutes == 30 && future.data?.text == "подготовить макет")
    }

    @Test func permissionAndSchemaForAllModules() throws {
        let f = Examples()
        for input in [course, job, "На борьбе 60 минут, нагрузка 7"] {
            let op = try action(input)
            let data = try #require(op.data)
            var denied = Grants()
            denied.blockedWrites = [data.category]
            #expect(throws: DomainError.forbidden) { try PolicyEngine.review(op, snapshot: Snapshot(owner: f.keys.owner), grants: denied) }
            var invalid = data
            invalid.kind = .fact
            #expect(throws: DomainError.invalid) { try invalid.validate() }
        }
        let privateJob = try action(job, shield: true)
        #expect(privateJob.data?.sensitivity == .device && privateJob.data?.audience == nil)
    }
}
