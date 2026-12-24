import Foundation
import MainDomain
import Testing
@testable import MainCore

struct NaturalLanguageTests {
    private func mutation(_ result: Intent) throws -> Mutation {
        guard case let .propose(value) = result else {
            if case let .reply(s) = result { Issue.record("Unexpected reply · \(s)") }
            throw DomainError.invalid
        }
        return value
    }
    private func answer(_ result: Intent) throws -> String {
        guard case let .reply(value) = result else { throw DomainError.invalid }
        return value
    }

    @Test func clarifyObligationAndNeverInferFromNegation() throws {
        let f = Examples()
        var chat = Conversation()
        let input = "Завтра у меня пара по истории с 10:00 до 11:00"
        #expect(try answer(chat.interpret(input, records: [], now: f.now)).contains("обязательное"))
        let chosen = try mutation(chat.interpret("Да, обязательная", records: [], now: f.now))
        #expect(chosen.data?.booking?.type == .fixed && chosen.data?.booking?.start == f.at(34))
        let rows = try f.snapshot([try #require(chosen.data)]).records
        let move = chat.interpret("Перенеси задачу пара по истории на завтра в 15:00", records: rows, now: f.now)
        #expect(try answer(move) == DomainError.fixed.title)
        let free = "Завтра с 14:00 до 15:00 необязательная встреча"
        #expect(try mutation(chat.interpret(free, records: rows, now: f.now)).data?.booking?.type == .flexible)
        _ = chat.interpret(input, records: [], now: f.now)
        if case .propose = chat.interpret("можно перенести", records: [], now: f.at(9)) { Issue.record("Expired") }
        _ = chat.interpret(input, records: [], now: f.now)
        if case .propose = chat.interpret("обязательная", records: [], now: f.now, confidential: true) { Issue.record("Crossed shield") }
    }

    @Test func contextualMovesKeepTaskIDAndCause() throws {
        let f = Examples()
        var chat = Conversation()
        var old = Draft("Проверить проект", kind: .task)
        old.due = f.at(42)
        let rows = try f.snapshot([old]).records
        let ask = chat.interpret("Найди время для Проверить проект на завтра", records: rows, now: f.now)
        #expect(try answer(ask).contains("Сколько"))
        let op = try mutation(chat.interpret("Примерно полчаса", records: rows, now: f.now))
        #expect(op.target == rows[0].id && op.verb == .editTask && op.expected == 1)
        #expect(op.data?.booking?.start == f.at(33) && op.data?.booking?.minutes == 30 && op.data?.due == f.at(42))
        let scheduled = try f.snapshot([try #require(op.data)]).records
        _ = chat.interpret("Я не успел проверить проект", records: scheduled, now: f.now)
        let moved = try mutation(chat.interpret("Из-за поездки, завтра в 15:00", records: scheduled, now: f.now))
        #expect(moved.data?.booking?.reason == "Из-за поездки" && moved.data?.booking?.start == f.at(39))
        let direct = try mutation(chat.interpret("Перенеси задачу проверить проект на завтра в 14:00", records: scheduled, now: f.now))
        #expect(direct.data?.booking?.start == f.at(38) && direct.data?.due == f.at(42))
        #expect(try answer(chat.interpret("Как прошёл день?", records: scheduled, now: f.now)).contains("Готово за день"))
    }

    @Test func ordinaryDeadlineAndWrestlingNegations() throws {
        let f = Examples()
        var chat = Conversation()
        _ = chat.interpret("Мне нужно проверить проект завтра к 18:00", records: [], now: f.now)
        let task = try mutation(chat.interpret("1 час 30 минут", records: [], now: f.now))
        #expect(task.data?.booking?.minutes == 90 && task.data?.due == f.at(42) && task.data?.text == "проверить проект")
        let log = try mutation(chat.interpret("Вчера на борьбе 75 минут, не получилось выйти из захвата", records: [], now: f.now))
        #expect(log.data?.training?.success == "" && log.data?.training?.difficulty == "выйти из захвата")
        #expect(log.data?.training?.load == nil && log.data?.training?.recovery == nil)
        #expect(log.data?.observed == f.now.addingTimeInterval(-86400))
    }

    @Test func retrievalParaphrasesAndSimilarPrefixes() throws {
        // Contrastive synthetic examples, not an estimate of general retrieval accuracy.
        let samples = [
            ("Встреча в пятницу", "Когда созвон?"),
            ("Интервью во вторник", "Когда собеседование?"),
            ("Срок сдачи в апреле", "Дедлайн"),
            ("Вуз рядом с центром", "Университет"),
            ("Борьба по четвергам", "Тренировка"),
            ("Вакансия в разработке", "Стажировка"),
            ("Протокол обмена", "Протокол"),
            ("Прототип окна", "Прототип")
        ]
        let f = Examples()
        let records = try f.snapshot(samples.map { Draft($0.0) }).records
        for (index, sample) in samples.enumerated() {
            let context = PersonalContext.retrieve(sample.1, records: records, mode: .local)
            #expect(context.ids == [records[index].id], "Query · \(sample.1)")
        }
        #expect(PersonalContext.retrieve("Космонавтика", records: records, mode: .local).ids.isEmpty)
        var job = Draft.entry(.job, title: "Зенит")
        job.vacancy?.stack = "Swift, SQL"
        var course = Draft.entry(.course, title: "Практикум")
        course.course?.parts = [GradePart("Коллоквиум", "9", "100")]
        let structured = try f.snapshot([job, course]).records
        #expect(PersonalContext.retrieve("Swift", records: structured, mode: .local).ids == [structured[0].id])
        #expect(PersonalContext.retrieve("Коллоквиум", records: structured, mode: .local).ids == [structured[1].id])
    }

    @Test func conversationalCorrectionsUseConfirmedModule() throws {
        let f = Examples()
        var chat = Conversation()
        let raw = "По физике: контрольная 7 вес 40%, экзамен 9 вес 60%"
        let draft = try #require(try mutation(chat.interpret(raw, records: [], now: f.now)).data)
        let rows = try f.snapshot([draft]).records
        chat.committed(rows.first, confidential: false, now: f.now)
        let change = try mutation(chat.interpret("Порог 9, округление до целого", records: rows, now: f.now))
        #expect(change.target == rows[0].id && change.data?.course?.result.risk == true)
        let course = try f.snapshot([try #require(change.data)]).records
        chat.committed(course.first, confidential: false, now: f.now)
        let prep = try mutation(chat.interpret("Выдели 45 минут на подготовку", records: course, now: f.now))
        #expect(prep.data?.booking?.related == course.first?.id)
        let job = try f.snapshot([Draft.entry(.job, title: "Зенит")]).records
        chat.committed(job.first, confidential: false, now: f.now)
        let step = try mutation(chat.interpret("Меня пригласили на интервью", records: job, now: f.now))
        #expect(step.data?.vacancy?.stage == .interview)
        chat.committed(job.first, confidential: false, now: f.now)
        let letter = try mutation(chat.interpret("Подготовь черновик", records: job, now: f.now))
        #expect(letter.data?.vacancy?.letter.contains("Зенит") == true)
        chat.committed(job.first, confidential: false, now: f.now)
        if case .propose = chat.interpret("Подготовь черновик", records: [], now: f.now) { Issue.record("Stale target") }
        let repeated = chat.interpret("По физике: тест 7 вес 40%, тест 8 вес 60%", records: [], now: f.now)
        #expect(try answer(repeated).contains("один раз"))
    }

    @Test func alternativeSlotAndExplicitDates() throws {
        let f = Examples()
        var chat = Conversation()
        let rows = try f.snapshot([f.task("Обязательный семинар", 90, at: f.at(34), type: .fixed)]).records
        let conflict = chat.interpret("Гибкая тренировка завтра с 11:00 до 12:00", records: rows, now: f.now)
        let response = try answer(conflict)
        #expect(response.contains("11:45") && response.contains("Ничего не изменено"))
        let op = try mutation(chat.interpret("Завтра мне нужно проверить проект к 16:00, займёт полтора часа", records: rows, now: f.now))
        #expect(op.data?.due == f.at(40) && op.data?.text == "проверить проект" && op.data?.booking?.minutes == 90)
        let future = chat.interpret("Тренировка завтра 80 минут, нагрузка 5", records: [], now: f.now)
        #expect(try answer(future).contains("прошедшие"))
        let impossible = chat.interpret("На тренировке 31.02.2026 45 минут", records: [], now: f.now)
        #expect(try answer(impossible).contains("дату"))
        let job = try mutation(chat.interpret("Нашёл вакансию Север, дедлайн 15.03.2030 в 17:00", records: [], now: f.now))
        #expect(job.data?.vacancy?.deadline == Intent.due("15.03.2030 17:00", now: f.now))
    }

    @Test func categoryGuardOnModelProposals() throws {
        let text = "Кстати, я обычно записываю расходы вечером"
        #expect(CandidateReader.likely(text))
        let op = try #require(try CandidateReader.decode(#"{"kind":"fact","quote":"записываю расходы вечером"}"#,
                                                       source: text, confidential: false))
        #expect(op.data?.sensitivity == .sensitive && op.data?.category == .finance)
        var grants = Grants()
        grants.blockedWrites.insert(.finance)
        #expect(throws: DomainError.forbidden) {
            try PolicyEngine.review(op, snapshot: Snapshot(owner: UUID()), grants: grants)
        }
    }

    @Test func retrievalOnLargerSyntheticProfile() throws {
        let f = Examples()
        let topics = ["Сверка отчёта", "Учебный проект", "Велосипед"]
        // Performance fixture must actually contain the requested date.
        let entries = [Draft("Метеор · встреча в офисе во вторник")] + (1..<500).map { Draft(topics[$0 % 3] + " \($0)") }
        let records = try f.snapshot(entries).records
        let seed = try #require(records.first)
        let elapsed = ContinuousClock().measure {
            let result = PersonalContext.retrieve("Когда созвон Метеора?", records: records, mode: .local)
            #expect(result.ids == [seed.id])
        }
        print("Synthetic retrieval (500 rows) · \(elapsed)")
        // Retaining the record for a factual answer without the date would
        // contradict the explicit missing-property acceptance criterion.
        let undated = try f.snapshot([Draft("Метеор · встреча в офисе")] + Array(entries.dropFirst())).records
        #expect(PersonalContext.retrieve("Когда созвон Метеора?", records: undated, mode: .local) == .empty)
    }

    @Test func planQuestionsUseOnlyVisibleUnchangedTasks() throws {
        let f = Examples()
        let input = "Надо бы проверить схему проекта"
        let op = try #require(try CandidateReader.decode(#"{"kind":"task","quote":"Надо бы проверить схему проекта"}"#,
                                                       source: input, confidential: false))
        let task = try #require(op.data)
        #expect(task.text == "проверить схему проекта")
        let rows = try f.snapshot([task, Draft("Собрать эскиз", kind: .task)]).records
        var chat = Conversation()
        let plan = "Что у меня на завтра?"
        let one = [rows[0]]
        _ = chat.interpret(plan, records: one, now: f.now)
        let change = try mutation(chat.interpret("25 минут", records: one, now: f.now))
        #expect(change.target == rows[0].id && change.verb == .editTask && change.data?.booking?.minutes == 25)
        #expect(change.data?.booking?.start == nil && change.data?.localContext == false)
        _ = chat.interpret(plan, records: rows, now: f.now)
        #expect(try answer(chat.interpret("40", records: rows, now: f.now)).contains("какой задаче"))
        let choice = try mutation(chat.interpret(Intent.reference(rows[1]), records: rows, now: f.now))
        #expect(choice.target == rows[1].id && choice.data?.booking?.minutes == 40)
        _ = chat.interpret(plan, records: one, now: f.now)
        var stale = one
        stale[0].revision += 1
        #expect(try answer(chat.interpret("40 минут", records: stale, now: f.now)).contains("актуальную"))
        _ = chat.interpret(plan, records: one, now: f.now)
        #expect(try answer(chat.interpret("отмена", records: one, now: f.now)).contains("изменений нет"))
    }

    @Test func eveningFollowUpSelectsFlexibleWorkOnly() throws {
        let f = Examples()
        let fixed = f.task("Зачёт", 60, at: f.at(11), type: .fixed)
        let rows = try f.snapshot([fixed, f.task("Плакат", 30, at: f.at(15))]).records
        var chat = Conversation()
        let report = try answer(chat.interpret("Подведи итоги дня", records: rows, now: f.at(20)))
        #expect(report.contains("Зачёт") && report.contains("закончить «Плакат»"))
        let move = try mutation(chat.interpret("Из-за поездки, завтра в 15:00", records: rows, now: f.at(20)))
        #expect(move.target == rows[1].id && move.data?.booking?.start == f.at(39))
        #expect(move.data?.booking?.reason == "Из-за поездки")
        let hardOnly = Planner.evening([rows[0]], now: f.at(20))
        #expect(!hardOnly.contains("перенести"))
    }
}
