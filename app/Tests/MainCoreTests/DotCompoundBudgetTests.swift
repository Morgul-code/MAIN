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

extension DotCompoundBudgetTests {
    @Test func explicitFunctionBindingIsAtomicAndScopeBounded() throws {
        let f = Examples()
        let q = "Где я храню инструмент для измерения температуры?"
        let rows = try f.snapshot([
            Draft("Для измерения температуры я использую термометр."),
            Draft("Свой термометр я храню в футляре."),
            Draft("Для измерения длины я использую рулетку."),
            Draft("Свою рулетку я храню в коробке."),
            Draft("Мой рюкзак весит 800 г.")
        ]).records
        let good = PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now)
        #expect(Set(good.ids) == Set(rows.prefix(2).map(\.id)))
        #expect(good.payload.contains("термометр") && good.payload.contains("футляре"))
        #expect(PersonalContext.retrieve(q, records: Array(rows.dropFirst()), mode: .local, now: f.now) == .empty)
        #expect(PersonalContext.retrieve(q, records: [rows[0]] + Array(rows.dropFirst(2)), mode: .local, now: f.now) == .empty)
        var revoked = rows
        revoked[0].clearRestoredPermissions()
        #expect(PersonalContext.retrieve(q, records: revoked, mode: .local, now: f.now) == .empty)
        let combined = PersonalContext.retrieve(String(q.dropLast()) + " и сколько весит мой рюкзак?", records: rows, mode: .local, now: f.now)
        #expect(Set(combined.ids) == Set([rows[0].id, rows[1].id, rows[4].id]))
        let conflict = try f.snapshot([
            Draft("Для измерения температуры я использую термометр."),
            Draft("Для измерения температуры я использую пирометр."),
            Draft("Свой термометр я храню в футляре.")
        ]).records
        #expect(PersonalContext.retrieve(q, records: conflict, mode: .local, now: f.now) == .empty)
        let denied = try f.snapshot([
            Draft("Для измерения температуры я не использую термометр."),
            Draft("Свой термометр я храню в футляре.")
        ]).records
        #expect(PersonalContext.retrieve(q, records: denied, mode: .local, now: f.now) == .empty)
        let otherOwner = try f.snapshot([
            Draft("Для измерения температуры я использую термометр."),
            Draft("Мой брат хранит термометр в футляре.")
        ]).records
        #expect(PersonalContext.retrieve(q, records: otherOwner, mode: .local, now: f.now) == .empty)
        for falseProperty in ["Я храню футляр для термометра в ящике.",
                              "В футляре брат хранит свой термометр.",
                              "Свой термометр я храню не в футляре."] {
            let mismatch = try f.snapshot([
                Draft("Для измерения температуры я использую термометр."),
                Draft(falseProperty)
            ]).records
            #expect(PersonalContext.retrieve(q, records: mismatch, mode: .local, now: f.now) == .empty)
        }
        let negativeBinding = try f.snapshot([
            Draft("Для измерения температуры я использую не термометр."),
            Draft("Свой термометр я храню в футляре.")
        ]).records
        #expect(PersonalContext.retrieve(q, records: negativeBinding, mode: .local, now: f.now) == .empty)
    }
}

extension DotCompoundBudgetTests {
    @Test func carriedSubjectProofCanSurviveWeakPronounVector() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Дедушка мне подарил шахматы."),
            Draft("Я убираю шахматы в шкаф.")
        ] + (1...22).map { Draft("Коробка №\($0) хранится в архиве.") }).records
        let q = "Кто мне подарил шахматы и где храню их?"
        let clauses = MemoryRanker.clauses(q)
        #expect(clauses.count == 2)
        let dense = Dictionary(uniqueKeysWithValues: rows.enumerated().map { i,r in
            (r.id, i == 1 ? 0.1 : 0.8 - Double(i)/1000)
        })
        let actual = PersonalContext.select(q, PersonalContext.authorizedRows(rows, mode: .local, audience: nil, now: f.now),
            .local, nil, f.now, cached: [:], similarities: [clauses[1]:dense])
        #expect(Set(actual.ids) == Set(rows.prefix(2).map(\.id)))
        var revoked = rows
        revoked[1].clearRestoredPermissions()
        let absent = PersonalContext.select(q, PersonalContext.authorizedRows(revoked, mode: .local, audience: nil, now: f.now),
            .local, nil, f.now, cached: [:], similarities: [clauses[1]:dense])
        #expect(absent.ids == [rows[0].id])
    }
}


extension DotCompoundBudgetTests {
    @Test func standalonePolarQuestionsRemainIndependentWithoutConjunction() throws {
        let question = "Где бинокль? Дочитал ли я журнал?"
        #expect(MemoryRanker.clauses(question) == ["Где бинокль", "Дочитал ли я журнал?"])
        #expect(MemoryRanker.clauses("Ты помнишь мои шахматы? Ты помнишь мой фартук?").count == 2)
        #expect(MemoryRanker.clauses("Где бинокль? Я уже дочитал журнал?").count == 2)
        #expect(MemoryRanker.clauses("Где бинокль? Дочитал ли я журнал? Когда репетиция?").count == 3)
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Бинокль лежит в шкафчике."),
            Draft("Я дочитал журнал."),
            Draft("Я дочитал альбом."),
            Draft("Штатив стоит у окна.")
        ]).records
        #expect(PersonalContext.retrieve("Где бинокль?", records: rows, mode: .local, now: f.now).ids == [rows[0].id])
        #expect(PersonalContext.retrieve("Дочитал ли я журнал?", records: rows, mode: .local, now: f.now).ids == [rows[1].id])
        let result = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(Set(result.ids) == Set(rows.prefix(2).map(\.id)))
        var revoked = rows
        revoked[1].clearRestoredPermissions()
        let absent = PersonalContext.retrieve(question, records: revoked, mode: .local, now: f.now)
        #expect(absent.ids == [rows[0].id])
    }

    @Test func standalonePolarQuestionsDoNotBroadenQuotesConditionsOrCommands() {
        let unsplit = [
            "«Где бинокль? Дочитал ли я журнал?»",
            "Если спрошу где бинокль? Дочитал ли я журнал?",
            "Где бинокль? Дочитал ли я журнал? Напиши письмо",
            "Где бинокль? Ты помнишь журнал, отправь письмо?",
            "Где лежат мои перчатки и шапка?",
            "Почему я выбрал стул, а не табурет?"
        ]
        for question in unsplit { #expect(MemoryRanker.clauses(question).count == 1, "\(question)") }
    }

    @Test func standalonePolarQuestionsStillCountAgainstTheFourClauseBudget() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Бинокль лежит в шкафчике."),
            Draft("Я дочитал журнал."),
            Draft("Я купил фонарь."),
            Draft("Я починил самокат."),
            Draft("Я открыл блокнот.")
        ]).records
        let question = "Где бинокль? Дочитал ли я журнал? Купил ли я фонарь? Починил ли я самокат? Открыл ли я блокнот?"
        let result = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(result.clarification?.contains("Разделите") == true)
        #expect(result.ids.isEmpty && result.payload.isEmpty && result.sources.isEmpty)
    }
}
