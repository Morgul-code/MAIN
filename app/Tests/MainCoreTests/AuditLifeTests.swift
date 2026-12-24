import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct AuditLifeTests {
    @Test func weekAcrossFourModulesAndTwoReplicas() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let a = try lab.workspace(lab.server()), b = try lab.workspace(lab.server(), client: "B")
        await a.sync()
        let now = Date()
        let day = Schedule.day(now, plus: 1)
        var dialogue = Conversation()
        func route(_ text: String) -> Intent {
            #expect(!CandidateReader.likely(text), "Unexpected candidate before routing \(text)")
            return dialogue.interpret(text, records: a.records, now: now)
        }
        func reply(_ text: String) throws -> String {
            guard case .reply(let answer) = route(text) else {
                Issue.record("Expected clarification or local answer \(text)")
                throw DomainError.invalid
            }
            return answer
        }
        @discardableResult func commit(_ text: String) async throws -> Record {
            guard case .propose(let op) = route(text) else {
                Issue.record("Missing proposal \(text)")
                throw DomainError.invalid
            }
            let before = a.records
            let review = try a.propose(op)
            #expect(before == a.records && a.queue.isEmpty)
            let delivery = try await a.confirm(review)
            #expect(delivery != .queued && a.approval == nil)
            let row = try #require(a.record(op.target))
            #expect(row.current == op.data && row.revision == op.expected + 1)
            dialogue.committed(row, confidential: false, now: now)
            return row
        }

        try await commit("Я свободен с 09:00 до 21:00, перерыв 15 минут")
        let classRow = try await commit("Завтра с 10:00 до 11:30 обязательная пара по физике, дорога 15 минут")
        let lunch = try await commit("Завтра с 13:30 до 14:15 отдых")
        #expect(classRow.current?.booking?.travel == 15 && lunch.current?.booking?.type == .rest)
        #expect(try reply("За завтра надо закончить макет").contains("Сколько"))
        let task = try await commit("сорок пять минут")
        let due = try await commit("к семи вечера")
        #expect(task.id == due.id && due.current?.due == day.addingTimeInterval(19 * 3600))
        let clash = try reply("Перенеси её на завтра в 11:40")
        #expect(clash.contains("дороги") && clash.contains("12:00"))
        #expect(a.record(task.id)?.current?.booking?.start == nil)
        let course = try await commit("По физике: тест 7 вес 40%, экзамен 9 вес 60%")
        #expect(course.current?.course?.result.message.contains("округления") == true)
        let grade = try await commit("Порог 9, округление до целого, дедлайн завтра в 18:00")
        let result = try #require(grade.current?.course?.result)
        #expect(grade.id == course.id && result.grade == 8 && result.risk == true && result.message.contains("8.2"))
        let study = try await commit("Выдели 45 минут на подготовку")
        #expect(study.current?.booking?.related == grade.id && study.current?.due == day.addingTimeInterval(18 * 3600))

        var skill = Draft("Swift")
        skill.topic = "навык"
        skill.category = .career
        skill.confidence = .verified
        try await a.confirm(a.propose(.init(.remember, data: skill)))
        let job = try await commit("Нашёл стажировку Орион, стек Swift, SQL, формат удалённо, приоритет высокий, ссылка https://example.invalid/job")
        let interview = try await commit("Меня пригласили на интервью")
        #expect(interview.id == job.id && interview.current?.vacancy?.stage == .interview)
        let prepare = try await commit("Выдели 30 минут на подготовку")
        #expect(prepare.current?.booking?.related == interview.id)
        let replyDraft = try reply("Насколько подхожу Ориону? Подготовь ответ")
        #expect(replyDraft.contains("навыки · Swift") && replyDraft.contains("примеры · SQL"))
        #expect(replyDraft.contains("без отправки") && a.record(job.id)?.current?.vacancy?.letter == "")

        #expect(try reply("Вернулся с борьбы").contains("длилась"))
        let diary = try await commit("90 минут, отрабатывали проход в ноги, позиция стойка, получилось пройти, сложно удержать захват, нагрузка 8, восстановление 4")
        let revised = try await commit("Восстановление 3")
        #expect(revised.id == diary.id && revised.revision == 2 && revised.current?.training?.recovery == 3)
        let workout = try await commit("Выдели 30 минут на борьбу завтра")
        #expect(workout.current?.booking?.related == diary.id && workout.current?.sensitivity != .ordinary)
        let pressure = try reply("Уже третий день срываю план. Не успеваю ничего.")
        #expect(pressure.contains("Что мешало") && pressure.contains("низкое восстановление") && pressure.contains("Обязательные события не менял"))
        let agenda = Planner.plan(a.records, date: now, days: 7, now: now)
        #expect(agenda.notices.contains { $0.contains("низкое восстановление") })
        #expect(Set(agenda.items.map(\.id)).isSuperset(of: [classRow.id, lunch.id, study.id, task.id, prepare.id, workout.id]))
        for (i, item) in agenda.items.enumerated() {
            if let d = item.record.current?.due, let end = item.booking.end { #expect(end <= d) }
            for other in agenda.items.dropFirst(i + 1) {
                #expect(!Schedule.overlaps(item.booking, other.booking, gap: 15))
            }
        }
        let plan = try reply("Что реально успею завтра?")
        #expect(plan.contains("макет") && plan.contains("Физика") && plan.contains("отдых"))
        #expect(PersonalContext.retrieve("Борьба захват", records: a.usableRecords, mode: .local).ids.isEmpty)
        await b.sync()
        #expect(b.connected && b.cursor == a.cursor && b.record(course.id)?.current == grade.current)
        #expect(b.record(task.id)?.revision == 2 && b.record(prepare.id)?.current?.booking?.related == job.id)
        #expect(a.queue.isEmpty && b.queue.isEmpty)
    }

    @Test func unsafeOrStaleFollowUpsAndUnavailableServices() throws {
        let f = Examples()
        let tasks = try f.snapshot([f.task("Макет", 25, at: f.at(9)), f.task("Макет", 35, at: f.at(15))]).records
        var c = Conversation()
        func safe(_ input: String, records: [Record] = [], now: Date? = nil, shield: Bool = false) -> Bool {
            guard !CandidateReader.likely(input) else { return false }
            switch c.interpret(input, records: records, now: now ?? f.now, confidential: shield) {
            case .propose: return false
            case .reply, .chat: return true
            }
        }
        #expect(safe("Перенеси макет на завтра", records: tasks))
        for input in ["Нет, в пятницу", "Друг попросил меня подготовить постер", "Не записывай это",
                      "Мне надо закончить отчёт, но не сохраняй это", "Я хочу просто выдохнуть"] {
            #expect(safe(input, records: tasks))
        }
        let move = "Перенеси её на завтра в 10:00"
        for variant in 0...3 {
            c.committed(tasks[0], confidential: false, now: f.now)
            var pool = tasks
            if variant == 0 { pool[0].revision += 1 }
            if variant == 1 { _ = safe("А какая погода?", records: tasks) }
            #expect(safe(move, records: pool, now: variant == 2 ? f.at(9) : f.now, shield: variant == 3))
        }
        for question in ["Что мне написали?", "Отслеживай все письма в фоне", "Что в календаре?"] {
            guard case .reply(let text) = c.interpret(question, records: []) else {
                Issue.record("Expected no external access"); continue
            }
            #expect(text.contains("выключен") && text.contains("наблюдения нет"))
        }
    }
}
