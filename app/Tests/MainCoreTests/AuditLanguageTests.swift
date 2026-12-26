import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct AuditLanguageTests {
    @Test func independentReadOnlyCalculations() throws {
        let f = Examples()
        var c = Conversation()
        func answer(_ text: String) throws -> String {
            guard case .reply(let body) = c.interpret(text, records: [], now: f.now) else {
                Issue.record("Expected read-only check for \(text)")
                throw DomainError.invalid
            }
            return body
        }
        let dispute = try answer("За тест 7 весом 40% и экзамен 9 весом 60% средний балл точно 9. Согласен?")
        #expect(dispute.contains("8,2") && dispute.contains("округления"))
        let revision = try answer("Проверил ведомость. За тест у меня тоже 9. Какой теперь итог?")
        #expect(revision.contains("= 9") && !revision.contains("8,2") && !revision.contains("Проверил"))
        #expect(try answer("Контрольная 5 весом 25% и зачёт 10 весом 75%. Какой средний балл?").contains("8,75"))
        #expect(try answer("Контрольная 5 весом 15% и зачёт 10 весом 75%. Какой средний балл?").contains("100 %"))
        let question = "Завтра пара до 11:30, затем дорога 15 минут и перерыв 15 минут. Отдых с 13:30. Макет на 45 минут нужен до 19:00, подготовка по физике на 30 минут до 18:00. Реально начать в 11:40? Предложи время обоих дел с перерывом между ними. Кратко."
        let plan = try answer(question)
        #expect(plan.contains("11:40 ещё рано") && plan.contains("12:00–12:30") && plan.contains("Когда закончится отдых"))
        let known = try answer(question.replacingOccurrences(of: "с 13:30.", with: "с 13:30 до 14:15."))
        #expect(known.contains("12:00–12:30") && known.contains("14:30–15:15"))
        let variation = try answer("Сегодня встреча до 12:00, дорога 35 минут и перерыв 10 минут. Отчёт на 40 минут до 17:00. Можно начать в 12:30?")
        #expect(variation.contains("12:45–13:25"))
    }

    @Test func actionClaimsFromTextAreNotReceipts() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let c = Dialogue(plan)
        http.linesToSend = [#"data: {"type":"response.output_text.delta","delta":"Я проверил ве"}"#,
                            #"data: {"type":"response.output_text.delta","delta":"домость. Результат есть."}"#,
                            #"data: {"type":"response.completed"}"#]
        c.draft = "Сколько по тесту?"
        await c.send()?.value
        #expect(c.exchanges.last?.withheld == true && c.exchanges.last?.answer.contains("Ничего не выполнено") == true)
        #expect(SavedDialogue.eligible(c, confidential: false).isEmpty)
        #expect(Dialogue.unsupportedReceipt("Письмо отправлено."))
        #expect(Dialogue.unsupportedReceipt("Создал задачу на завтра"))
        #expect(Dialogue.unsupportedReceipt("Записал в план среды: занятие в 18:00."))
        #expect(Dialogue.unsupportedReceipt("Записал в память MAIN: возвращение после отпуска."))
        #expect(Dialogue.unsupportedReceipt("В локальной памяти MAIN пока пусто, записей нет."))
        #expect(!Dialogue.unsupportedReceipt("Я могу записать это в план после подтверждения."))
        #expect(Dialogue.statusQuery("А почему ты внутри приложения нигде это не записал?"))
        #expect(!Dialogue.unsupportedReceipt("Я не отправил письмо. Могу составить текст."))
        #expect(!Dialogue.unsupportedReceipt("Как бы ты проверил ведомость?"))
    }

    @Test func ambiguousOperationStatusDoesNotReachProvider() {
        let c = Dialogue(MockProvider(delay: .zero))
        for question in ["Статус письма?", "Ты это отправил?", "Письмо отправлено?", "Что с операцией?"] {
            c.draft = question
            #expect(c.send() == nil)
            #expect(c.exchanges.last?.localOperation == true && c.exchanges.last?.receipt == nil)
            #expect(c.exchanges.last?.state == .complete)
        }
    }

    @Test func thirtyRoutesWithoutModelInference() {
        enum Route { case extraction, card, reply, chat }
        let cases: [(Route, [String])] = [
            (.extraction, ["Обычно я читаю на кухне", "По вторникам занимаюсь йогой", "Я люблю длинные прогулки",
                           "Мне предстоит написать конспект", "Моя цель в этом году — изучить итальянский",
                           "С недавних пор мне легче работать в тишине", "Мне нравится рисовать",
                           "После семинара собираюсь уточнить требования"]),
            (.card, ["Завтра надо доделать плакат, займёт 20 минут", "Мне нужно разобрать почту, займёт 15 минут",
                     "Нашла вакансию Лотос, стек Java", "По статистике: проект 8 вес 100%",
                     "Послезавтра с 14:00 до 15:00 обязательная лекция", "Создай задачу купить лампу"]),
            (.reply, ["Не записывай это", "Что реально успею сегодня?", "Подведи итоги дня",
                      "За завтра надо закончить макет", "Вернулся с тренировки", "Покажи задачи",
                      "Завтра с 12:00 до 13:00 встреча", "Что мне написали?", "Перенеси её на завтра"]),
            (.chat, ["Третий раз отложил, специально тянул время", "Мне нужно отдохнуть",
                     "Кажется, мне удобнее короткие занятия", "У меня всё сорвалось, побудь рядом",
                     "Он сказал, что мне надо купить молоко", "Стоит ли мне учиться утром?",
                     "Если бы я предпочитал бег, всё было бы иначе"])
        ]
        var total = 0, successes = 0
        for (expected, examples) in cases {
            for example in examples {
                var c = Conversation()
                let actual: Route
                if CandidateReader.likely(example) { actual = .extraction }
                else {
                    switch c.interpret(example, records: []) {
                    case .propose: actual = .card
                    case .reply: actual = .reply
                    case .chat: actual = .chat
                    }
                }
                total += 1
                if actual == expected { successes += 1 }
                else { Issue.record("M31 route mismatch \(example) · \(actual)") }
            }
        }
        print("M31 routing \(successes)/\(total)")
        #expect(total == 30)
    }

    @Test func modelTaskCanBeClarifiedOnlyAfterApproval() throws {
        let f = Examples()
        var c = Conversation()
        let input = "После обеда мне предстоит проверить эскиз моста"
        let op = try #require(try CandidateReader.decode(#"{"kind":"task","quote":"проверить эскиз моста"}"#,
                                                       source: input, confidential: false))
        let data = try #require(op.data)
        #expect(data.booking == nil && data.due == nil && data.audience == nil && !data.localContext)
        let rows = try f.snapshot([data]).records
        if case .propose = c.interpret("двадцать минут", records: rows, now: f.now) {
            Issue.record("No implicit reference before approval")
        }
        c.committed(rows[0], confidential: false, now: f.now)
        guard case .propose(let revision) = c.interpret("двадцать минут", records: rows, now: f.now) else {
            Issue.record("Expected explicit duration card"); return
        }
        #expect(revision.verb == .editTask && revision.target == rows[0].id && revision.expected == 1)
        #expect(revision.data?.booking?.minutes == 20 && revision.data?.booking?.start == nil)
        #expect(revision.data?.localContext == false && revision.data?.audience == nil)
    }

    @Test func explicitPauseAndPrivacyOverrideInferenceAndFollowUps() {
        var c = Conversation()
        for input in ["Хватит, сделаем паузу.", "Пауза", "Давай пока остановимся", "Мэйн, не беспокой меня",
                      "Только локально. Я предпочитаю короткие занятия", "Не отправляй это в облако, мне нужно разобраться с письмом",
                      "Без облака, обычно разбираю задачи утром"] {
            _ = c.interpret("Мне надо разобрать чертежи", records: [])
            #expect(!CandidateReader.likely(input) && !CandidateReader.permissible(input))
            guard case .reply(let answer) = c.interpret(input, records: []) else {
                Issue.record("Expected local stop"); continue
            }
            #expect(!answer.contains("?") && c.follow == nil)
        }
        #expect(!Conversation.requestsPause("Когда будет пауза между занятиями?"))
    }
}
