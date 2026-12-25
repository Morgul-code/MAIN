import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotCompoundBudgetTests {
    @Test func fifthClauseCannotSilentlyDisappear() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Кларнет лежит в футляре"),
            Draft("Скрипка находится на полке"),
            Draft("Рожок в шкафу"),
            Draft("Ноутбук заряжается на столе"),
            Draft("Тромбон лежит в кладовке")
        ]).records
        let question = "Где кларнет и где скрипка и где рожок и где ноутбук и где тромбон?"
        let response = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(response.clarification?.contains("Разделите") == true)
        #expect(response.ids.isEmpty && response.payload.isEmpty && response.sources.isEmpty)
        let four = PersonalContext.retrieve("Где кларнет и где скрипка и где рожок и где ноутбук?",
                                           records: rows, mode: .local, now: f.now)
        #expect(four.clarification == nil)
        #expect(Set(four.ids) == Set(rows.prefix(4).map(\.id)))
    }

    @Test func unrelatedLongQuestionDoesNotInventMemory() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Кларнет лежит в футляре")]).records
        let response = PersonalContext.retrieve(
            "Где находится Осло и где вулкан и кто такой Байрон и как испечь хлеб и где Токио?",
            records: rows, mode: .local, now: f.now)
        #expect(response == .empty)
    }

    @Test func aliasEvidenceBudgetCannotSilentlyOmitAnAnswer() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Мой велосипед называется Комета"),
            Draft("Комета красного цвета"),
            Draft("Кларнет лежит в футляре"),
            Draft("Скрипка находится на полке"),
            Draft("Рожок в шкафу")
        ]).records
        let response = PersonalContext.retrieve(
            "Какого цвета мой велосипед и где кларнет и где скрипка и где рожок?",
            records: rows, mode: .local, now: f.now)
        #expect(response.clarification?.contains("Разделите") == true)
        #expect(response.ids.isEmpty && response.payload.isEmpty && response.sources.isEmpty)
        let shorter = PersonalContext.retrieve("Какого цвета мой велосипед и где кларнет?",
                                             records: rows, mode: .local, now: f.now)
        #expect(shorter.clarification == nil)
        #expect(Set(shorter.ids) == Set(rows.prefix(3).map(\.id)))
    }
    @Test func coordinatedPronounQuestionsAreIndependentButContrastIsNot() throws {
        let q = "Ты помнишь мой кларнет, а ты помнишь мой ноутбук?"
        #expect(MemoryRanker.clauses(q) == ["Ты помнишь мой кларнет", "ты помнишь мой ноутбук?"])
        #expect(MemoryRanker.clauses("Где мой ремень, а мог ли я оставить ключи в шкафу?").count == 2)
        #expect(MemoryRanker.clauses("Почему я выбрал стул, а не табурет?").count == 1)
        #expect(MemoryRanker.clauses("Где лежат мои перчатки и шапка?").count == 1)
        let f = Examples()
        let rows = try f.snapshot([Draft("Мой кларнет лежит в футляре"),
                                   Draft("Мой ноутбук заряжается на столе")]).records
        let actual = PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now)
        #expect(Set(actual.ids) == Set(rows.map(\.id)) && actual.clarification == nil)
    }
}
