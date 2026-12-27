import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct TypedEvidenceTests {
    @Test func explicitPropertyAndSubjectAreBothRequired() {
        let brand = EvidenceSufficiency("Какая марка моего синтезатора?")
        #expect(!brand.permits(SearchTerms(Draft("Мой фотоаппарат марки Solaris"))))
        #expect(brand.permits(SearchTerms(Draft("Синтезатор марки Nord"))))
        let temp = EvidenceSufficiency("Какая температура в духовке?")
        #expect(!temp.permits(SearchTerms(Draft("Я включаю духовку в 18:20"))))
        #expect(temp.permits(SearchTerms(Draft("В духовке 180 градусов"))))
    }

    @Test func statedUnknownValueIsNotEvidence() {
        let color = EvidenceSufficiency("Какого цвета мой шарф?")
        #expect(!color.permits(SearchTerms(Draft("Цвет шарфа не указан"))))
        #expect(!color.permits(SearchTerms(Draft("У меня шарф, не знаю его цвет"))))
        #expect(color.permits(SearchTerms(Draft("Мой шарф бордовый"))))
    }

    @Test func differentRelationCannotFulfillPurchasePlace() {
        let place = EvidenceSufficiency("Где я купил скрипку?")
        #expect(!place.permits(SearchTerms(Draft("Я купил скрипку за 9000 рублей"))))
        #expect(place.permits(SearchTerms(Draft("Я купил скрипку в магазине Лира"))))
        #expect(!place.permits(SearchTerms(Draft("Я купил скрипку. В магазине был рояль"))))
    }

    @Test func explicitSubjectCarriesIntoReferentialClause() {
        let donor = EvidenceSufficiency("Кто мне подарил фонарик?")
        let storage = EvidenceSufficiency("Где я храню его?", inherited: donor.subject)
        #expect(!storage.subject.isEmpty)
        #expect(!storage.permits(SearchTerms(Draft("Я храню тетрадь в ящике"))))
        #expect(storage.permits(SearchTerms(Draft("Я храню фонарик в ящике"))))
    }

    @Test func eventNeedsMatchingRelationAndTimeValue() {
        let slot = EvidenceSufficiency("Когда у меня собеседование в Янтаре?")
        #expect(!slot.permits(SearchTerms(Draft("Для стажировки в Янтаре нужно изучить Java"))))
        #expect(slot.permits(SearchTerms(Draft("Интервью в Янтаре во вторник"))))
    }
}

extension TypedEvidenceTests {
    @Test func questionOperatorWinsOverIncidentalPropertyWord() {
        let slot = EvidenceSufficiency("Когда мое интервью в фирме Лотос?")
        #expect(slot.relation == .eventTime)
        #expect(!slot.permits(SearchTerms(Draft("Фирма Лотос ищет разработчика Swift"))))
        #expect(slot.permits(SearchTerms(Draft("Интервью в фирме Лотос назначено на среду"))))
    }

    @Test func unitsCannotBeReplacedByUnrelatedNumbers() {
        let mass = EvidenceSufficiency("Сколько весит рюкзак?")
        #expect(mass.relation == .mass)
        #expect(!mass.permits(SearchTerms(Draft("Моя сумка весит 2 кг"))))
        #expect(!mass.permits(SearchTerms(Draft("Рюкзак куплен за 1800 рублей"))))
        #expect(mass.permits(SearchTerms(Draft("Рюкзак весит два килограмма"))))
        let duration = EvidenceSufficiency("Сколько минут длится репетиция?")
        #expect(!duration.permits(SearchTerms(Draft("Репетиция начинается в 19:25"))))
        #expect(duration.permits(SearchTerms(Draft("Репетиция длится сорок пять минут"))))
        let temp = EvidenceSufficiency("Какая температура в комнате?")
        #expect(temp.permits(SearchTerms(Draft("В комнате двадцать три градуса"))))
    }

    @Test func typedValueReplacesLegacyFacetWithoutRemovingSubject() {
        let question = "Какого цвета мой платок?"
        let proof = EvidenceSufficiency(question)
        let old = SearchTerms.Requirements(question.normalized, typedRelation: proof.relation)
        let right = SearchTerms(Draft("Мой платок бирюзовый"))
        #expect(old.permits(right) && proof.permits(right))
        #expect(!proof.permits(SearchTerms(Draft("Моя куртка бирюзовая"))))
    }

    @Test func onsetRequiresActualStartAndOwner() {
        let query = EvidenceSufficiency("Когда я начал заниматься плаванием?")
        #expect(query.relation == .onset)
        #expect(!query.permits(SearchTerms(Draft("Я занимаюсь плаванием по четвергам"))))
        #expect(!query.permits(SearchTerms(Draft("Мой брат начал заниматься плаванием в 2020 году"))))
        #expect(query.permits(SearchTerms(Draft("Я начал заниматься плаванием в 2021 году"))))
    }

    @Test func explicitClassRequiresClassMember() {
        let query = EvidenceSufficiency("Что я выращиваю из овощей?")
        #expect(query.relation == .restrictedCategory)
        #expect(!query.permits(SearchTerms(Draft("Я выращиваю розы"))))
        #expect(!query.permits(SearchTerms(Draft("Я покупаю морковь"))))
        #expect(!query.permits(SearchTerms(Draft("Моя сестра выращивает капусту"))))
        #expect(query.permits(SearchTerms(Draft("Я выращиваю морковь"))))
    }
}

extension TypedEvidenceTests {
    @Test func reasonsNeedStatedReasonNotJustActivity() {
        let q = EvidenceSufficiency("Почему я беру складной зонт?")
        #expect(!q.permits(SearchTerms(Draft("Я беру складной зонт на прогулки."))))
        #expect(q.permits(SearchTerms(Draft("Я беру складной зонт, потому что он помещается в сумку."))))
    }
    @Test func dimensionsNeedARealMeasurement() {
        let q = EvidenceSufficiency("Какая длина моего ковра?")
        #expect(!q.permits(SearchTerms(Draft("Мой ковер подарила бабушка."))))
        #expect(q.permits(SearchTerms(Draft("Длина моего ковра два метра."))))
        #expect(!q.permits(SearchTerms(Draft("Мой ковер стоил 3000 рублей."))))
    }
    @Test func earningsCannotBeInferredFromShiftOrExpense() {
        let q = EvidenceSufficiency("Сколько мне платят за перевод?")
        #expect(!q.permits(SearchTerms(Draft("Перевод я делаю по средам два часа."))))
        #expect(!q.permits(SearchTerms(Draft("Я купил словарь за 750 рублей."))))
        #expect(q.permits(SearchTerms(Draft("Мне платят за перевод 1800 рублей."))))
    }
    @Test func ownerCountNeedsQuantityOfTheRequestedObject() {
        let q = EvidenceSufficiency("Сколько у меня пластинок?")
        #expect(!q.permits(SearchTerms(Draft("У соседа шесть пластинок."))))
        #expect(!q.permits(SearchTerms(Draft("У меня пять коробок с пластинками."))))
        #expect(q.permits(SearchTerms(Draft("У меня шесть пластинок."))))
    }
    @Test func explicitOtherActorDoesNotBecomeOwnerAction() {
        let q = EvidenceSufficiency("Какие монеты я собираю?")
        #expect(!q.permits(SearchTerms(Draft("Друг Павел собирает монеты с кораблями."))))
        #expect(q.permits(SearchTerms(Draft("Я собираю монеты с птицами."))))
        #expect(q.permits(SearchTerms(Draft("Другой набор монет я собираю для коллекции."))))
    }
}

extension TypedEvidenceTests {
    @Test func donorCanFollowVerbButMustIdentifyAnActor() {
        let q = EvidenceSufficiency("Кто подарил мне походный фонарь?")
        let requirements = SearchTerms.Requirements("Кто подарил мне походный фонарь?", typedRelation: q.relation)
        func supported(_ text: String) -> Bool {
            let item = SearchTerms(Draft(text))
            return q.permits(item) && requirements.permits(item)
        }
        #expect(supported("Походный фонарь мне подарила тетя Вера."))
        #expect(supported("Походный фонарь мне подарил мой коллега."))
        #expect(supported("Мой отец мне подарил походный фонарь."))
        #expect(!supported("Походный фонарь мне подарили на выставке."))
        #expect(!supported("Моей сестре подарил походный фонарь дедушка."))
        #expect(!supported("Походный фонарь мне подарили. Бабушка мне подарила кружку."))
    }

    @Test func requestedTransactionMustBeStatedInMatchingAssertion() {
        let q = EvidenceSufficiency("Какие плакаты я продаю?")
        #expect(q.permits(SearchTerms(Draft("Я продаю плакаты с кораблями."))))
        #expect(q.permits(SearchTerms(Draft("Плакаты с птицами я продаю."))))
        #expect(!q.permits(SearchTerms(Draft("Я коллекционирую плакаты с кораблями."))))
        #expect(!q.permits(SearchTerms(Draft("Я посещаю клуб любителей плакатов."))))
        #expect(!q.permits(SearchTerms(Draft("Моя сестра продает плакаты."))))
        #expect(!q.permits(SearchTerms(Draft("Я продаю книги. Коллекция плакатов находится дома."))))
        let buy = EvidenceSufficiency("Какие пластинки я покупаю?")
        #expect(buy.permits(SearchTerms(Draft("Я покупаю джазовые пластинки."))))
        #expect(!buy.permits(SearchTerms(Draft("Я продаю джазовые пластинки."))))
        #expect(!buy.permits(SearchTerms(Draft("Я не покупаю джазовые пластинки."))))
        #expect(!buy.permits(SearchTerms(Draft("Я купил джазовые пластинки."))))
        let past = EvidenceSufficiency("Какие пластинки я купил?")
        #expect(past.permits(SearchTerms(Draft("Пластинки я купил на рынке."))))
        #expect(!past.permits(SearchTerms(Draft("Сергей купил джазовые пластинки."))))
    }
}

extension TypedEvidenceTests {
    @Test func countAcceptsInflectedNounWithRequestedModifier() {
        let q = EvidenceSufficiency("Сколько у меня деревянных ложек?")
        #expect(q.permits(SearchTerms(Draft("У меня есть четыре деревянные ложки."))))
        #expect(!q.permits(SearchTerms(Draft("У меня четыре металлические ложки."))))
        #expect(!q.permits(SearchTerms(Draft("У меня четыре коробки с деревянными ложками."))))
        #expect(!q.permits(SearchTerms(Draft("У сестры четыре деревянные ложки."))))
    }
}

extension TypedEvidenceTests {
    @Test func retrievalDoesNotReturnTopicalFallbackForMissingTransaction() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Я коллекционирую плакаты с кораблями."),
            Draft("Друг Павел продает плакаты с птицами."),
            Draft("Я продаю книги на ярмарке."),
            Draft("У меня есть четыре деревянные ложки."),
            Draft("Походный фонарь мне подарила тетя Вера."),
            Draft("Я купил походный рюкзак.")
        ]).records
        let examples: [(String, [Int])] = [
            ("Какие плакаты я продаю?", []),
            ("Сколько у меня деревянных ложек?", [3]),
            ("Кто подарил мне походный фонарь?", [4]),
            ("Кто подарил мне походный фонарь и сколько у меня деревянных ложек?", [3, 4])
        ]
        for (question, expected) in examples {
            let result = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
            #expect(Set(result.ids) == Set(expected.map { rows[$0].id }), Comment(rawValue: question))
        }
    }
    @Test func pastActionTimeRequiresTheSameActionOwnerAndTemporalValue() throws {
        let q = "Когда я подписал договор?"
        let proof = EvidenceSufficiency(q)
        #expect(proof.relation == .pastEvent)
        for text in ["Я подписал договор.", "Я подписал договор. Вечером прочитал письмо.",
                     "Коллега подписал договор в пятницу.", "Я не подписал договор в пятницу.",
                     "Я подписал заявление в пятницу. Договор лежит на столе."] {
            #expect(!proof.permits(SearchTerms(Draft(text))), "\(text)")
        }
        #expect(proof.permits(SearchTerms(Draft("Я подписал договор в пятницу."))))
        let received = EvidenceSufficiency("Когда мне вручили медаль?")
        #expect(received.relation == .pastEvent)
        #expect(!received.permits(SearchTerms(Draft("Мне вручили медаль на церемонии."))))
        #expect(!received.permits(SearchTerms(Draft("Брату вручили медаль в мае."))))
        #expect(received.permits(SearchTerms(Draft("Мне вручили медаль в мае."))))
        let f = Examples()
        let rows = try f.snapshot([Draft("Я подписал договор."), Draft("Я подписал заявление в пятницу.")]).records
        #expect(PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now) == .empty)
    }

    @Test func namedEventRequiresItsOwnSubject() throws {
        let proof = EvidenceSufficiency("В какой день заседание комиссии?")
        #expect(proof.relation == .eventTime)
        #expect(!proof.permits(SearchTerms(Draft("Заседание клуба в четверг."))))
        #expect(proof.permits(SearchTerms(Draft("Заседание комиссии в пятницу."))))
    }
    @Test func alternateSlotGrammarStillRequiresRequestedValueAndSubject() throws {
        let cases: [(String, EvidenceSufficiency.Relation, String, String)] = [
            ("Сколько стоят мои глиняные кувшины?", .price,
             "Мои глиняные кувшины стоят 900 рублей.", "У меня три глиняные кувшина."),
            ("Какой высоты мой шкаф?", .dimension,
             "Высота моего шкафа 190 см.", "Высота моего стола 80 см."),
            ("Где лежит синяя перчатка?", .storage,
             "Синяя перчатка лежит в сумке.", "Красная перчатка лежит в ящике."),
            ("Сколько фарфоровых блюдец у меня?", .count,
             "У меня пять фарфоровых блюдец.", "У брата пять стеклянных блюдец.")
        ]
        for (question, relation, positive, negative) in cases {
            let proof = EvidenceSufficiency(question)
            #expect(proof.relation == relation, "\(question)")
            #expect(proof.permits(SearchTerms(Draft(positive))), "\(positive)")
            #expect(!proof.permits(SearchTerms(Draft(negative))), "\(negative)")
        }
    }
    @Test func broadTransactionRequiresOwnerObjectAndNamedVenue() throws {
        for question in ["Что я покупаю в мастерской?", "Какие товары я покупаю в мастерской?"] {
            let proof = EvidenceSufficiency(question)
            #expect(proof.relation == .ownerTransaction)
            #expect(proof.permits(SearchTerms(Draft("В мастерской я покупаю льняную ткань."))))
            for text in ["В мастерской я продаю льняную ткань.", "В мастерской мой брат покупает льняную ткань.",
                         "Я покупаю льняную ткань в магазине.", "Я покупаю в мастерской.", "В мастерской я не покупаю ткань."] {
                #expect(!proof.permits(SearchTerms(Draft(text))), "\(text)")
            }
        }
        let restricted = EvidenceSufficiency("Какие льняные ткани я покупаю?")
        #expect(!restricted.permits(SearchTerms(Draft("Я покупаю шерстяную ткань."))))
    }
    @Test func eventPredicateDoesNotIncludeCaseEnding() throws {
        let lecture = EvidenceSufficiency("Во сколько моя лекция по биологии?")
        #expect(lecture.relation == .eventTime)
        #expect(lecture.permits(SearchTerms(Draft("Я зарегистрировался на лекции по биологии в 13:15."))))
        #expect(!lecture.permits(SearchTerms(Draft("Я зарегистрировался на лекции по химии в 13:15."))))
        let session = EvidenceSufficiency("Когда мое заседание комиссии?")
        #expect(session.permits(SearchTerms(Draft("На заседании комиссии я буду в четверг."))))
    }
    @Test func widerSemanticPoolRequiresDirectTypedProofAndIsBounded() throws {
        let f = Examples()
        let question = "Какова масса моего рюкзака?"
        let rows = try f.snapshot([
            Draft("Мой рюкзак весит 800 г."),
            Draft("Мой рюкзак зелёный."),
            Draft("Чемодан весит 4 кг.")
        ]).records
        let dense = [rows[0].id: 0.20, rows[1].id: 0.82, rows[2].id: 0.75]
        func select(_ records: [Record], _ scores: [UUID: Double]) -> PersonalContext {
            PersonalContext.select(question, PersonalContext.authorizedRows(records, mode: .local, audience: nil, now: f.now),
                                   .local, nil, f.now, cached: [:], similarities: [question: scores])
        }
        let result = select(rows, dense)
        #expect(result.ids == [rows[0].id] && result.payload.contains("800 г"))
        #expect(select(Array(rows.dropFirst()), dense) == .empty)
        var revoked = rows
        revoked[0].clearRestoredPermissions()
        #expect(select(revoked, dense) == .empty)
        let many = try f.snapshot([Draft("Мой рюкзак весит 800 г.")] +
            (1...20).map { Draft("Коробка №\($0) хранится в архиве.") }).records
        var ranked = [many[0].id: 0.20]
        for (i, row) in many.dropFirst().enumerated() { ranked[row.id] = 0.75 + Double(i)/1000 }
        #expect(select(many, ranked) == .empty) // no expansion outside bounded pool
        let conflict = try f.snapshot([Draft("Мой рюкзак весит 800 г."),
                                       Draft("Мой рюкзак весит 600 г."),
                                       Draft("Мой рюкзак зелёный.")]).records
        let conflictScores = [conflict[0].id: 0.20, conflict[1].id: 0.21, conflict[2].id: 0.82]
        #expect(select(conflict, conflictScores) == .empty) // cannot pick between proofs
        #expect(PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now).ids == [rows[0].id])
    }
}

extension TypedEvidenceTests {
    @Test func namedEventLocationNeedsVenueNotDate() throws {
        let q = "Где репетиция оркестра?"
        let proof = EvidenceSufficiency(q)
        #expect(proof.relation == .eventLocation)
        #expect(proof.permits(SearchTerms(Draft("Репетиция оркестра в камерном зале."))))
        #expect(proof.permits(SearchTerms(Draft("Репетиция оркестра в четверг в 18:30 в зале."))))
        for text in ["Репетиция оркестра в четверг в 18:30.",
                     "Репетиция хора в камерном зале.",
                     "Репетиция оркестра в четверг. Концерт в зале.",
                     "Репетиция оркестра после концерта в зале.",
                     "Репетиция оркестра возможно в зале.",
                     "Репетиция оркестра не в зале.",
                     "Репетиция оркестра в домашнем расписании.",
                     "Репетиция оркестра в клубном расписании.",
                     "Место репетиции оркестра неизвестно."] {
            #expect(!proof.permits(SearchTerms(Draft(text))), "\(text)")
        }
        let f = Examples()
        let rows = try f.snapshot([Draft("Репетиция оркестра в четверг в 18:30."),
                                   Draft("Репетиция хора в камерном зале.")]).records
        #expect(PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now) == .empty)
    }

    @Test func explicitObjectLocationNeedsOwnObjectAndPlace() throws {
        let proof = EvidenceSufficiency("Где находятся мои почтовые марки?")
        #expect(proof.relation == .objectLocation)
        #expect(proof.permits(SearchTerms(Draft("Почтовые марки я держу в альбоме."))))
        for text in ["Я держу монеты в альбоме.", "Почтовые марки я держу.",
                     "Мой брат держит почтовые марки в альбоме.",
                     "Почтовые марки я держу не в альбоме.",
                     "Возможно, почтовые марки лежат в альбоме."] {
            #expect(!proof.permits(SearchTerms(Draft(text))))
        }
        #expect(!proof.permits(SearchTerms(Draft("Почтовые марки я держу в четверг."))))
        #expect(!proof.permits(SearchTerms(Draft("Почтовые марки я храню. Купюры лежат в ящике."))))
    }
}

extension TypedEvidenceTests {
    @Test func spokenDurationAndColorNeedValueNotOnlyTopic() throws {
        let duration = EvidenceSufficiency("Сколько занимает моя поездка до стадиона?")
        #expect(duration.relation == .duration)
        #expect(duration.permits(SearchTerms(Draft("Моя поездка до стадиона занимает 18 минут."))))
        #expect(!duration.permits(SearchTerms(Draft("Моя поездка до стадиона начинается в 18:30."))))
        #expect(!duration.permits(SearchTerms(Draft("Поездка до школы занимает 18 минут."))))
        #expect(!duration.permits(SearchTerms(Draft("Во время поездки до стадиона я читал 18 минут."))))
        let color = EvidenceSufficiency("Какого цвета мой чехол?")
        #expect(color.relation == .attribute)
        #expect(color.permits(SearchTerms(Draft("Мой чехол сиреневого цвета."))))
        #expect(!color.permits(SearchTerms(Draft("Мой чехол без указания цвета."))))
        #expect(!color.permits(SearchTerms(Draft("Моя сумка сиреневого цвета."))))
    }
}

extension TypedEvidenceTests {
    @Test func explicitActualActionIsNotAPlanOrDifferentObject() throws {
        let completed = EvidenceSufficiency("Уже ли я починил проигрыватель?")
        #expect(completed.relation == .completedAction)
        #expect(completed.permits(SearchTerms(Draft("Я уже починил проигрыватель."))))
        #expect(completed.permits(SearchTerms(Draft("Я еще не починил проигрыватель."))))
        for text in ["Если найду запчасти, починю проигрыватель.",
                     "Сосед починил проигрыватель.",
                     "Я починил приемник. Проигрыватель еще сломан."] {
            #expect(!completed.permits(SearchTerms(Draft(text))), "\(text)")
        }
        let use = EvidenceSufficiency("Какую кисть я использую для лакировки дерева?")
        #expect(use.relation == .currentUse)
        #expect(use.permits(SearchTerms(Draft("Для лакировки дерева я использую плоскую кисть."))))
        for text in ["Для лакировки дерева я не использую кисть.",
                     "Я использую кисть для покраски металла.",
                     "Сосед использует кисть для лакировки дерева.",
                     "Я планирую использовать кисть для лакировки дерева."] {
            #expect(!use.permits(SearchTerms(Draft(text))), "\(text)")
        }
        let software = EvidenceSufficiency("Какой редактор я использую?")
        #expect(software.permits(SearchTerms(Draft("Я работаю в редакторе Inkscape."))))
        #expect(!software.permits(SearchTerms(Draft("Мой друг работает в редакторе Gimp."))))
        #expect(!software.permits(SearchTerms(Draft("Я не работаю в редакторе Inkscape."))))
        #expect(!software.permits(SearchTerms(Draft("Я работаю в мастерской."))))
        let playing = EvidenceSufficiency("На какой гитаре я уже играю?")
        #expect(playing.relation == .currentUse)
        #expect(playing.permits(SearchTerms(Draft("Я играю на классической гитаре."))))
        #expect(!playing.permits(SearchTerms(Draft("Я хочу научиться играть на классической гитаре."))))
    }

    @Test func varietyMustBeStatedNotMerelyMentioned() throws {
        let q = "Какой сорт смородины я выращиваю?"
        let proof = EvidenceSufficiency(q)
        #expect(proof.relation == .variety)
        #expect(proof.permits(SearchTerms(Draft("Я выращиваю смородину сорта Селеченская."))))
        #expect(!proof.permits(SearchTerms(Draft("Сорт смородины не записан."))))
        #expect(!proof.permits(SearchTerms(Draft("Я выращиваю малину сорта Арбат."))))
        #expect(!proof.permits(SearchTerms(Draft("Я поливаю смородину."))))
        #expect(!proof.permits(SearchTerms(Draft("Сорт смородины я пока выбираю."))))
        #expect(!proof.permits(SearchTerms(Draft("Сорт смородины: Селеченская."))))
        let bare = EvidenceSufficiency("Какой сорт смородины?")
        #expect(bare.permits(SearchTerms(Draft("Сорт смородины: Селеченская."))))
        let favorite = EvidenceSufficiency("Какой сорт яблок я люблю?")
        #expect(favorite.permits(SearchTerms(Draft("Мой любимый сорт яблок — Антоновка."))))
        #expect(!favorite.permits(SearchTerms(Draft("Я выращиваю яблоки сорта Антоновка."))))
        #expect(!proof.permits(SearchTerms(Draft("Мой любимый сорт смородины — Селеченская."))))
        let f = Examples()
        let rows = try f.snapshot([Draft("Сорт смородины не записан."),
                                   Draft("Я выращиваю малину сорта Арбат.")]).records
        #expect(PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now) == .empty)
    }
}

extension TypedEvidenceTests {
    @Test func hourlyIncomeRequiresAmountAndNamedOccupation() throws {
        let q = "Сколько я получал за час работы переводчиком?"
        let proof = EvidenceSufficiency(q)
        #expect(proof.relation == .income)
        #expect(proof.permits(SearchTerms(Draft("За час работы переводчиком мне платили 700 рублей."))))
        for text in ["Мой брат получает 700 рублей за час работы переводчиком.",
                     "Я работал переводчиком.",
                     "За час работы редактором мне платили 700 рублей.",
                     "Моя работа переводчиком заняла 7 часов."] {
            #expect(!proof.permits(SearchTerms(Draft(text))), "\(text)")
        }
    }
}

extension TypedEvidenceTests {
    @Test func provenanceIsNotLimitedToGiftsAndNeedsNamedSource() throws {
        let q = "От кого у меня настольная лампа?"
        let proof = EvidenceSufficiency(q)
        #expect(proof.relation == .provenance)
        for text in ["Настольную лампу мне подарила бабушка.",
                     "Настольная лампа мне досталась от дедушки.",
                     "Я получил настольную лампу от наставника.",
                     "Я купил настольную лампу у соседа."] {
            #expect(proof.permits(SearchTerms(Draft(text))), "\(text)")
        }
        for text in ["Настольную лампу мне подарили.",
                     "Настольная лампа мне досталась от кого-то.",
                     "Я купил настольную лампу.",
                     "Моя сестра купила настольную лампу у соседа.",
                     "Я получил табурет от наставника. Настольная лампа на столе.",
                     "Настольную лампу планирую купить у соседа."] {
            #expect(!proof.permits(SearchTerms(Draft(text))), "\(text)")
        }
        let gift = EvidenceSufficiency("Кто подарил мне настольную лампу?")
        #expect(!gift.permits(SearchTerms(Draft("Я купил настольную лампу у соседа."))))
    }
}

extension TypedEvidenceTests {
    @Test func namedDatabaseClassAndFavoriteSweetHaveDirectEvidence() throws {
        let q = "Какую СУБД я использую в Орионе?"
        let proof = EvidenceSufficiency(q)
        #expect(proof.relation == .databaseUse)
        #expect(proof.permits(SearchTerms(Draft("В моем проекте Орион используется SQLite."))))
        for text in ["В моем проекте Вектор используется SQLite.",
                     "В Орионе не используется SQLite.",
                     "В Орионе используется Krita.",
                     "Мой брат использует SQLite в Орионе.",
                     "В Орионе используется SQL."] {
            #expect(!proof.permits(SearchTerms(Draft(text))), "\(text)")
        }
        let sweets = EvidenceSufficiency("Какие сладости мне нравятся?")
        #expect(sweets.relation == .restrictedCategory)
        #expect(sweets.permits(SearchTerms(Draft("Мне нравится фруктовый мармелад."))))
        #expect(!sweets.permits(SearchTerms(Draft("Мне не нравится мармелад."))))
        #expect(!sweets.permits(SearchTerms(Draft("Моему другу нравится мармелад."))))
        #expect(!sweets.permits(SearchTerms(Draft("Мне нравится луковый суп."))))
    }
}


extension TypedEvidenceTests {
    @Test func literalSizeDoesNotTreatPriceOrDistanceAsDimension() {
        let q = EvidenceSufficiency("Какой размер моей толстовки?")
        #expect(q.relation == .size)
        #expect(q.subject == EvidenceSufficiency("Какой размер толстовки?").subject)
        #expect(!q.permits(SearchTerms(Draft("Моя рубашка размера L."))))
        #expect(!q.permits(SearchTerms(Draft("Толстовку я купил за 6300 рублей."))))
        #expect(!q.permits(SearchTerms(Draft("В толстовке я пробежал 20 м."))))
        #expect(!q.permits(SearchTerms(Draft("Размер скидки на толстовку 35%."))))
        var tagged = Draft("Толстовку я купил вчера.")
        tagged.topic = "Размер L"
        #expect(!q.permits(SearchTerms(tagged)))
        #expect(q.permits(SearchTerms(Draft("Моя толстовка размера L."))))
        #expect(q.permits(SearchTerms(Draft("Моя толстовка 48 размера."))))
    }

    @Test func actualSelectedBreedNeedsAStatedBreed() {
        let q = EvidenceSufficiency("Какой породы собаку я в итоге выбрал?")
        #expect(q.relation == .breed)
        #expect(!q.permits(SearchTerms(Draft("Я хочу завести собаку, но пока выбираю породу."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат выбрал собаку породы корги."))))
        #expect(!q.permits(SearchTerms(Draft("Я планирую завести собаку породы корги."))))
        #expect(q.permits(SearchTerms(Draft("Я выбрал собаку породы корги."))))
    }

    @Test func purchaseVenueIsNotDateDiscountOrPayment() {
        let q = EvidenceSufficiency("Где я купил рояль?")
        #expect(q.relation == .location)
        #expect(!q.permits(SearchTerms(Draft("Рояль я купил в феврале за 90000 рублей."))))
        #expect(!q.permits(SearchTerms(Draft("Рояль я купил на распродаже в кредит."))))
        #expect(!q.permits(SearchTerms(Draft("Я хочу купить рояль в магазине Нота."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат купил рояль в магазине Нота."))))
        #expect(q.permits(SearchTerms(Draft("Рояль я купил в магазине Нота."))))
        #expect(q.permits(SearchTerms(Draft("Я купил рояль в мае у знакомого."))))
    }

    @Test func actorGuardDoesNotConfuseObjectPrefixWithRelative() {
        let notebook = EvidenceSufficiency("Где я купил тетрадь для рисования?")
        #expect(notebook.relation == .location)
        #expect(notebook.permits(SearchTerms(Draft("Тетрадь для рисования я купил в книжном магазине."))))
        #expect(!notebook.permits(SearchTerms(Draft("Моя тетя купила тетрадь для рисования в книжном магазине."))))
        #expect(!notebook.permits(SearchTerms(Draft("Мой дядя купил тетрадь для рисования в книжном магазине."))))
        #expect(!notebook.permits(SearchTerms(Draft("Мой дедушка купил тетрадь для рисования в книжном магазине."))))
    }

    @Test func containedCountNeedsNamedUnitsInActualContainer() {
        let q = EvidenceSufficiency("Сколько страниц в дневнике?")
        #expect(q.relation == .containedCount)
        #expect(!q.permits(SearchTerms(Draft("Дневник я начал вести 12 мая."))))
        #expect(!q.permits(SearchTerms(Draft("Дневник открыт на 20 странице."))))
        #expect(!q.permits(SearchTerms(Draft("В учебнике 120 страниц, а дневник лежит рядом."))))
        #expect(!q.permits(SearchTerms(Draft("Я планирую записать 120 страниц в дневнике."))))
        #expect(q.permits(SearchTerms(Draft("В дневнике 120 страниц."))))
        #expect(q.permits(SearchTerms(Draft("В дневнике две страницы."))))
    }

    @Test func missingRequestedFieldsStayEmptyDuringLexicalRetrieval() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Я хочу взять попугая, но пока выбираю породу."),
            Draft("Я купил жилет за 4300 рублей."),
            Draft("Гитару я купил в октябре за 25000 рублей."),
            Draft("В пятницу в 8:00 у меня урок по геологии."),
            Draft("Конспект по геологии лежит в зелёной папке.")
        ]).records
        for question in [
            "Какой породы попугая я в итоге выбрал?",
            "Какого размера жилет?",
            "Где я купил гитару?",
            "Сколько листов в зелёной папке с конспектом по геологии?"
        ] {
            #expect(PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now).ids.isEmpty)
        }
    }
}


extension TypedEvidenceTests {
    @Test func materialRequiresLiteralCompositionOfRequestedObject() {
        let q = EvidenceSufficiency("Из какого материала сделана моя рамка?")
        #expect(q.relation == .material)
        for source in ["Моя рамка из бука.", "Я вырезал рамку из березы.", "Рамку я сделал сам из прочного пластика."] {
            #expect(q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        for source in ["Рамка из Италии.", "Чехол рамки сшит из кожи.", "Рамка покрыта лаком.", "Я собираюсь сделать рамку из бука.", "Рамка сделана не из бука.", "Шкатулка изготовлена из бука, а рамка была у друга."] {
            #expect(!q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        var tagged = Draft("Рамку я купил вчера."); tagged.topic = "Рамка из бука"
        #expect(!q.permits(SearchTerms(tagged)))
        let actor = EvidenceSufficiency("Какой материал использовал мастер для создания подставки?")
        #expect(actor.relation == .material)
        #expect(actor.permits(SearchTerms(Draft("Мастер вырезал подставку из ясеня."))))
        #expect(!actor.permits(SearchTerms(Draft("Я сделал подставку из ясеня."))))
        #expect(!actor.permits(SearchTerms(Draft("Мастер сделал скульптуру из ясеня, а подставка лежала рядом."))))
    }

    @Test func materialRetrievalDoesNotUseAnIncidentalMakingCue() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Я сделал обложку альбома из кожи."),
            Draft("Альбом я купил за 3000 рублей."),
            Draft("Шкатулку я изготовил из ясеня.")
        ]).records
        #expect(PersonalContext.retrieve("Из чего сделан альбом?", records: rows, mode: .local, now: f.now).ids.isEmpty)
        #expect(PersonalContext.retrieve("Из чего сделана шкатулка?", records: rows, mode: .local, now: f.now).ids == [rows[2].id])
    }
}


extension TypedEvidenceTests {
    @Test func explicitPhysicalPlacementProvesStorageWithoutStorageVerb() {
        let q = EvidenceSufficiency("Где я храню квитанцию?")
        #expect(q.relation == .storage)
        for source in ["Я вложил квитанцию в зеленую папку.", "Квитанцию я подписал и поместил в конверт.", "Квитанцию я убрал в сейф."] {
            #expect(q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        for source in ["Я вложил билет в конверт рядом с квитанцией.", "Я планирую вложить квитанцию в конверт.", "Мой брат вложил квитанцию в конверт.", "Я вложил квитанцию в конверт, но потом вынул ее.", "Квитанцию я купил вчера."] {
            #expect(!q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        let money = EvidenceSufficiency("Где я храню деньги?")
        #expect(!money.permits(SearchTerms(Draft("Я вложил деньги в акции."))))
    }

    @Test func retrievalFindsLiteralPlacementInsteadOfTopicalObject() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Я нашел старую квитанцию за электричество."),
            Draft("Я вложил паспорт в конверт рядом с квитанцией."),
            Draft("Квитанцию я подписал и поместил в зеленую папку.")
        ]).records
        #expect(PersonalContext.retrieve("Где я храню квитанцию?", records: rows, mode: .local, now: f.now).ids == [rows[2].id])
    }
}


extension TypedEvidenceTests {
    @Test func negativeCauseNeedsDeniedActionAndActualReason() {
        let q = EvidenceSufficiency("Почему я не использовал удлинитель?")
        #expect(q.relation == .negativeCause)
        #expect(q.permits(SearchTerms(Draft("Я не использовал удлинитель, потому что он сломан."))))
        #expect(!q.permits(SearchTerms(Draft("Я использовал удлинитель, потому что розетка далеко."))))
        #expect(!q.permits(SearchTerms(Draft("Я не использовал переходник, потому что удлинитель сломан."))))
        #expect(!q.permits(SearchTerms(Draft("Я не использовал удлинитель."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат не использовал удлинитель, потому что он сломан."))))
        let intent = EvidenceSufficiency("Почему я не хочу брать чужой инструмент?")
        #expect(intent.permits(SearchTerms(Draft("Я не хочу брать чужой инструмент, потому что боюсь его повредить."))))
        #expect(!intent.permits(SearchTerms(Draft("Я собираюсь купить свой инструмент, потому что дома нет инструментов."))))
    }
}


extension TypedEvidenceTests {
    @Test func invertedCompletionInheritsObjectNotTransferDestination() throws {
        let question = "Когда я сдал фотоаппарат на диагностику и забирал ли я его уже?"
        let clauses = MemoryRanker.clauses(question)
        #expect(clauses.count == 2)
        let first = EvidenceSufficiency(clauses[0])
        #expect(first.relation == .pastEvent)
        #expect(first.referent == SearchTerms.tokens("фотоаппарат"))
        let second = EvidenceSufficiency(clauses[1], inherited: first.referent)
        #expect(second.relation == .completedAction)
        #expect(second.subject == first.referent)
        #expect(second.permits(SearchTerms(Draft("Я пока не забирал фотоаппарат из сервиса."))))
        #expect(!second.permits(SearchTerms(Draft("Я забирал штатив из сервиса."))))
        #expect(!second.permits(SearchTerms(Draft("Я собираюсь забрать фотоаппарат из сервиса."))))
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Фотоаппарат я сдал на диагностику 15 апреля."),
            Draft("Я пока не забирал фотоаппарат из сервиса."),
            Draft("Я забирал штатив из сервиса.")
        ]).records
        #expect(Set(PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now).ids) == Set([rows[0].id, rows[1].id]))
    }
}


extension TypedEvidenceTests {
    @Test func serviceQuoteSeparatesWorkFromPartPurchaseAndSettlement() {
        let q = EvidenceSufficiency("Сколько стоит замена ремешка?")
        #expect(q.relation == .servicePrice)
        for source in ["Мастер обещал заменить ремешок за 800 рублей.", "Замена ремешка стоит 800 рублей."] {
            #expect(q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        for source in ["Я купил ремешок за 800 рублей.", "Мастер обещал заменить батарею за 800 рублей.", "Замена ремешка неизвестна, ремешок стоит 800 рублей.", "Я заменил ремешок и купил ремешок за 800 рублей."] {
            #expect(!q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        let settle = EvidenceSufficiency("Сколько я заплатил за замену ремешка?")
        #expect(settle.relation != .servicePrice) // settlement is not a service quote
    }

    @Test func retrievalFindsQuoteRatherThanPurchaseOfPart() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Я купил аккумулятор за 1700 рублей."),
            Draft("Мастер обещал заменить аккумулятор за 500 рублей."),
            Draft("Замена дисплея стоит 3500 рублей.")
        ]).records
        #expect(PersonalContext.retrieve("Сколько стоит замена аккумулятора?", records: rows, mode: .local, now: f.now).ids == [rows[1].id])
    }
}


extension TypedEvidenceTests {
    @Test func explicitNegativeFrequencyAndInvertedPronounPurchase() throws {
        let question = "Почему я не использовал фонарь в октябре и когда я его купил?"
        let clauses = MemoryRanker.clauses(question)
        #expect(clauses.count == 2)
        let first = EvidenceSufficiency(clauses[0])
        #expect(first.relation == .negativeCause)
        #expect(first.referent == SearchTerms.tokens("фонарь"))
        #expect(first.permits(SearchTerms(Draft("В октябре я ни разу не использовал фонарь, потому что не было отключений света."))))
        let second = EvidenceSufficiency(clauses[1], inherited: first.referent)
        #expect(second.relation == .pastEvent)
        #expect(second.subject == first.referent)
        #expect(second.permits(SearchTerms(Draft("Фонарь я купил в августе."))))
        #expect(!second.permits(SearchTerms(Draft("Компас я купил в августе."))))
    }
}


extension TypedEvidenceTests {
    @Test func purchasedObjectPriceNeedsActualPurchaseRatherThanBorrowing() {
        let q = EvidenceSufficiency("Сколько стоил купленный журнал?")
        #expect(q.relation == .purchasePrice)
        #expect(q.permits(SearchTerms(Draft("Журнал я купил в киоске за 250 рублей."))))
        #expect(!q.permits(SearchTerms(Draft("Журнал я взял у друга, новый стоит 250 рублей."))))
        #expect(!q.permits(SearchTerms(Draft("Журнал я купил вчера и заплатил за газету 250 рублей."))))
        #expect(!q.permits(SearchTerms(Draft("Журнал лежит на столе, я купил газету за 250 рублей."))))
        #expect(!q.permits(SearchTerms(Draft("Я купил обложку журнала за 250 рублей."))))
        #expect(q.permits(SearchTerms(Draft("Новый журнал, «Море», я купил в киоске за 250 рублей."))))
    }
    @Test func clubSupportIsNotAnActivityAtNearbyClub() {
        let q = EvidenceSufficiency("Какой футбольный клуб я поддерживаю?")
        #expect(q.relation == .clubSupport)
        #expect(q.permits(SearchTerms(Draft("Я болею за футбольный клуб «Вымпел»."))))
        #expect(!q.permits(SearchTerms(Draft("Я хожу в футбольный клуб рядом с домом."))))
        #expect(!q.permits(SearchTerms(Draft("Я болею за хоккейный клуб «Вымпел»."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат поддерживает футбольный клуб «Вымпел»."))))
        #expect(!q.permits(SearchTerms(Draft("Я не поддерживаю футбольный клуб «Вымпел»."))))
    }
}


extension TypedEvidenceTests {
    @Test func invertedCompletionCanUseExplicitSameOwnerReferentAcrossContrast() {
        let q = EvidenceSufficiency("Купил ли я уже саксофон?")
        #expect(q.relation == .completedAction)
        #expect(q.permits(SearchTerms(Draft("Я записался на занятия игры на саксофоне, но инструмент еще не купил."))))
        #expect(!q.permits(SearchTerms(Draft("Я записался на занятия игры на саксофоне и флейте, но инструмент еще не купил."))))
        #expect(!q.permits(SearchTerms(Draft("Я записался на занятия игры на саксофоне, но флейту еще не купил."))))
        #expect(!q.permits(SearchTerms(Draft("Я записался на занятия игры на саксофоне, но инструмент мой брат еще не купил."))))
        let read = EvidenceSufficiency("Дочитал ли я сборник?")
        #expect(read.permits(SearchTerms(Draft("Я выбрал сборник, но еще не дочитал его."))))
    }
}


extension TypedEvidenceTests {
    @Test func courseExamNeedsExplicitSameSubjectExamAssertion() {
        let q = EvidenceSufficiency("Сдавал ли я уже экзамен по фотографии?")
        #expect(q.relation == .completedAction)
        #expect(q.permits(SearchTerms(Draft("Я записался на курсы фотографии, но экзамен еще не сдавал."))))
        #expect(!q.permits(SearchTerms(Draft("Я записался на курсы кулинарии, но экзамен еще не сдавал."))))
        #expect(!q.permits(SearchTerms(Draft("Я записался на курсы фотографии."))))
        #expect(!q.permits(SearchTerms(Draft("Я записался на курсы фотографии, но тест еще не сдавал."))))
    }
    @Test func recipientObligationCarriesExactDocumentToCompletion() throws {
        let q = "Кому нужно передать договор и передавал ли я его уже?"
        let parts = MemoryRanker.clauses(q)
        #expect(parts.count == 2)
        let first = EvidenceSufficiency(parts[0])
        #expect(first.referent == SearchTerms.tokens("договор"))
        let second = EvidenceSufficiency(parts[1], inherited: first.referent)
        #expect(second.permits(SearchTerms(Draft("Я еще не передавал договор менеджеру."))))
        #expect(!second.permits(SearchTerms(Draft("Я передавал квитанцию менеджеру."))))
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Договор нужно передать менеджеру Алексею сегодня."),
            Draft("Я еще не передавал договор менеджеру."),
            Draft("Я передавал квитанцию менеджеру.")
        ]).records
        #expect(Set(PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now).ids) == Set([rows[0].id, rows[1].id]))
    }
}



extension TypedEvidenceTests {
    @Test func documentedPetPreparationRequiresOwnedAnimalFoodAndFrequency() {
        let q = EvidenceSufficiency("Я регулярно готовлю еду для своего питомца?")
        #expect(q.relation == .documentedActivity)
        #expect(q.permits(SearchTerms(Draft("Каждое утро я нарезаю овощи для моего кролика."))))
        #expect(q.permits(SearchTerms(Draft("Кошка моя любит кормиться мясом, поэтому я каждый день подготавливаю его в отдельном контейнере."))))
        for source in ["Я купил корм для своего кролика.", "Я нарезаю овощи для моего кролика.", "Каждое утро я нарезаю овощи для завтрака, моя кошка спит.", "Мой брат регулярно готовит корм для моего кролика.", "Я планирую каждый день готовить корм для моей кошки."] {
            #expect(!q.permits(SearchTerms(Draft(source))), "\(source)")
        }
        var tagged = Draft("Каждый день я готовлю чай."); tagged.topic = "Питомец корм"
        #expect(!q.permits(SearchTerms(tagged)))
    }

    @Test func documentedResearchRequiresAuthorshipAndResearchDomain() {
        let q = EvidenceSufficiency("Ты участвовал в составлении документов для научного исследования?")
        #expect(q.relation == .documentedActivity)
        #expect(q.permits(SearchTerms(Draft("Я помогала оформлять протоколы по исследованию качества воды."))))
        for source in ["Я читал отчеты по исследованию качества воды.", "Я помогал готовить документы для издательства.", "Мой коллега составлял отчеты по исследованию.", "Я собираюсь оформлять отчеты по исследованию."] {
            #expect(!q.permits(SearchTerms(Draft(source))), "\(source)")
        }
    }

    @Test func documentedIllustrationDistinguishesCreationFromViewing() {
        let q = EvidenceSufficiency("Ты рисуешь что-нибудь связанное с литературой?")
        #expect(q.relation == .documentedActivity)
        #expect(q.permits(SearchTerms(Draft("Вечерами увлекаюсь созданием иллюстраций к сказкам."))))
        #expect(!q.permits(SearchTerms(Draft("Я нашел книгу с красивыми иллюстрациями."))))
        #expect(!q.permits(SearchTerms(Draft("Я рисую иллюстрации для рекламы."))))
        #expect(!q.permits(SearchTerms(Draft("Моя сестра рисует иллюстрации к сказкам."))))
    }

    @Test func documentedLearningRequiresDomainAndStatedDefensiveSkill() {
        let q = EvidenceSufficiency("Как я улучшил защиту на тренировках по фехтованию?")
        #expect(q.relation == .documentedActivity)
        #expect(q.permits(SearchTerms(Draft("На тренировке я научился парировать выпад рапирой."))))
        #expect(!q.permits(SearchTerms(Draft("На тренировке я научился наносить удар шпагой."))))
        #expect(!q.permits(SearchTerms(Draft("На тренировке я научился блокировать удар в волейболе."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат на тренировке научился парировать выпад рапирой."))))
    }

    @Test func genericActivityRecoversOnlyUniqueAuthorizedLiteralProof() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Я читал научно-популярные книги."),
            Draft("В лаборатории я помогала оформлять протоколы по исследованию воды."),
            Draft("Я оформлял материалы для издательства.")
        ]).records
        let question = "Ты участвовал в составлении документов для научного исследования?"
        #expect(PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now).ids == [rows[1].id])
        let missing = try f.snapshot([Draft("Я читал отчеты по исследованию воды."), Draft("Мой коллега оформлял отчеты по исследованию воды.")]).records
        #expect(PersonalContext.retrieve(question, records: missing, mode: .local, now: f.now).ids.isEmpty)
    }
}


extension TypedEvidenceTests {
    @Test func scopedCareNeedsActualMethodAndRequestedObject() {
        let q = EvidenceSufficiency("Как я ухаживаю за кожаным ремнем?")
        #expect(q.relation == .scopedActivity)
        #expect(q.permits(SearchTerms(Draft("Я протираю кожаный ремень мягкой тканью."))))
        #expect(!q.permits(SearchTerms(Draft("Я купил кожаный ремень вчера."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат протирает кожаный ремень."))))
        let capability = EvidenceSufficiency("Ты умеешь ухаживать за комнатными растениями, чтобы они не высыхали?")
        #expect(capability.relation == .scopedActivity)
        #expect(!capability.permits(SearchTerms(Draft("Я купил комнатные растения."))))
        let reflected = EvidenceSufficiency("Ты часто думаешь о том, как ухаживать за посудой?")
        #expect(reflected.relation == .scopedActivity)
        #expect(!reflected.permits(SearchTerms(Draft("Я планирую купить посуду."))))
        #expect(MemoryRanker.clauses("Ты часто думаешь о том, как ухаживать за посудой?").count == 1)
    }
    @Test func scopedLearningNeedsExactTopicAndMethod() {
        let q = EvidenceSufficiency("Как я учусь читать греческие буквы в свободное время?")
        #expect(q.relation == .scopedActivity)
        #expect(q.permits(SearchTerms(Draft("Я учусь читать греческие буквы по карточкам."))))
        #expect(!q.permits(SearchTerms(Draft("При чтении учебников я подчеркиваю формулы."))))
    }
    @Test func scopedEventExperienceDoesNotEraseActivityOrRelativeClause() {
        let q = EvidenceSufficiency("Я когда-то участвовал в чемпионате по шахматам?")
        #expect(q.relation == .scopedActivity)
        #expect(q.permits(SearchTerms(Draft("Я принимал участие в чемпионате по шахматам."))))
        #expect(!q.permits(SearchTerms(Draft("Я участвовал в спектакле."))))
        let viewing = "Ты когда-нибудь смотрел музыкальный спектакль, где выступали дети?"
        #expect(MemoryRanker.clauses(viewing).count == 1)
        let event = EvidenceSufficiency(MemoryRanker.clauses(viewing)[0])
        #expect(event.relation == .scopedActivity)
        #expect(!event.permits(SearchTerms(Draft("Я участвовал в спектакле."))))
    }
    @Test func appearanceAndPreservationDiscriminateEvidenceScope() {
        let appearance = "Ты не помнишь, как выглядела та самая ваза?"
        #expect(MemoryRanker.clauses(appearance).count == 1)
        let q = EvidenceSufficiency(MemoryRanker.clauses(appearance)[0])
        #expect(q.relation == .scopedActivity)
        #expect(q.permits(SearchTerms(Draft("Ваза была круглая и синяя."))))
        #expect(!q.permits(SearchTerms(Draft("Вазу я купил вчера."))))
        let fruit = EvidenceSufficiency("Как я сохранял ягоды, чтобы они не испортились?")
        #expect(fruit.relation == .scopedActivity)
        #expect(fruit.permits(SearchTerms(Draft("Я заморозил клубнику в контейнере."))))
        #expect(!fruit.permits(SearchTerms(Draft("Я хранил лук в ящике."))))
        let vegetables = EvidenceSufficiency("Как ты хранил овощи, чтобы они не портились до весны?")
        #expect(vegetables.permits(SearchTerms(Draft("Я поместил лук в ящики, чтобы он дольше хранился."))))
        #expect(vegetables.permits(SearchTerms(Draft("Я собрал морковь и поместил ее в контейнер, чтобы дольше хранилась."))))
    }
    @Test func explicitFieldAndPostHolidayContextCannotBeReplacedByTopic() {
        let field = EvidenceSufficiency("Как я изучаю растения в полевых условиях?")
        #expect(!field.permits(SearchTerms(Draft("Я изучаю растения в лаборатории."))))
        #expect(field.permits(SearchTerms(Draft("Я изучаю растения на местности."))))
        let holiday = EvidenceSufficiency("Ты когда-нибудь убирал украшения после праздника?")
        #expect(!holiday.permits(SearchTerms(Draft("Я убирал украшения перед праздником."))))
        #expect(holiday.permits(SearchTerms(Draft("Я убирал украшения после торжества."))))
    }
}


extension TypedEvidenceTests {
    @Test func protectiveReasonRequiresSameReferentialRoleAndLiteralRestriction() throws {
        let q = EvidenceSufficiency("Почему я избегаю мелких деталей рядом с ней?")
        #expect(q.relation == .documentedActivity)
        #expect(q.permits(SearchTerms(Draft("Я не даю ей мелкие детали, потому что она может подавиться."))))
        #expect(q.permits(SearchTerms(Draft("Я не даю ей мелкие детали, потому что она может их проглотить."))))
        #expect(!q.permits(SearchTerms(Draft("Я не даю ему мелкие детали, потому что он может подавиться."))))
        #expect(!q.permits(SearchTerms(Draft("Я не даю ей мелкие детали."))))
        #expect(!q.permits(SearchTerms(Draft("Мой брат не дает ей мелкие детали, потому что она может подавиться."))))
        #expect(!q.permits(SearchTerms(Draft("Я собираюсь купить мелкие детали, потому что она может подавиться."))))
        let f = Examples()
        let rows = try f.snapshot([Draft("Я не даю ей мелкие детали, потому что она может подавиться."), Draft("Я не даю ему мелкие детали, потому что он может подавиться.")]).records
        #expect(PersonalContext.retrieve("Почему я избегаю мелких деталей рядом с ней?", records: rows, mode: .local, now: f.now).ids == [rows[0].id])
    }
}

extension TypedEvidenceTests {
    @Test func explicitPhysicalAttributeNeedsLiteralSubjectAndValue() {
        let cases: [(String, EvidenceSufficiency.Relation, String, String, String, String, String)] = [
            ("Сколько весит виолончель?", .mass, "Виолончель весит 3 кг.",
             "Диктофон весит 300 г.", "виолончель", "Виолончель стоит в чехле.", "5 кг"),
            ("Какого цвета мой термос?", .attribute, "Мой термос бордовый.",
             "Мой дождевик бордовый.", "термос", "Мой термос стоит на полке.", "бордовый"),
            ("Какая марка моего микроскопа?", .brand, "Микроскоп марки Optika.",
             "Телескоп марки Optika.", "микроскоп", "Микроскоп стоит на полке.", "марка Optika"),
            ("Какой объем моего аквариума?", .volume, "Объем аквариума 80 литров.",
             "Объем ведра 10 литров.", "аквариум", "Аквариум стоит на полу.", "80 л"),
            ("Какая длина моей линейки?", .dimension, "Длина моей линейки 30 см.",
             "Длина рейки 50 см.", "линейка", "Линейка лежит на столе.", "30 см"),
            ("Какая температура в парнике?", .temperature, "В парнике 24 градуса.",
             "В гараже 12 градусов.", "парник", "Парник находится у забора.", "24 градуса")
        ]
        for (question, relation, positive, wrongSubject, subjectTag, wrongValue, valueTag) in cases {
            let proof = EvidenceSufficiency(question)
            #expect(proof.relation == relation && !proof.subject.isEmpty, "\(question)")
            var actual = Draft(positive); actual.topic = "Общие заметки"
            #expect(proof.permits(SearchTerms(actual)), "\(question)")
            var taggedSubject = Draft(wrongSubject); taggedSubject.topic = subjectTag
            #expect(!proof.permits(SearchTerms(taggedSubject)), "\(question): subject supplied only by topic")
            var taggedValue = Draft(wrongValue); taggedValue.topic = valueTag
            #expect(!proof.permits(SearchTerms(taggedValue)), "\(question): value supplied only by topic")
        }
        let proof = EvidenceSufficiency("Сколько весит виолончель?")
        #expect(!proof.permits(SearchTerms(Draft("Виолончель стоит в чехле, а диктофон весит 300 г."))))
        #expect(proof.permits(SearchTerms(Draft("Виолончель весит 3 кг, а диктофон находится в чехле."))))
    }

    @Test func topicCanRetrieveButCannotProveExplicitMass() throws {
        let f = Examples()
        let question = "Сколько весит виолончель?"
        var distractor = Draft("Диктофон весит 300 г."); distractor.topic = "виолончель"
        var actual = Draft("Виолончель весит 3 кг."); actual.topic = "музыкальные инструменты"
        let records = try f.snapshot([distractor, actual]).records
        let misleading = [records[0].id: 0.99, records[1].id: 0.20]
        func select(_ rows: [Record]) -> PersonalContext {
            PersonalContext.select(question, PersonalContext.authorizedRows(rows, mode: .local, audience: nil, now: f.now),
                                   .local, nil, f.now, cached: [:], similarities: [question: misleading])
        }
        #expect(PersonalContext.retrieve(question, records: [records[0]], mode: .local, now: f.now) == .empty)
        #expect(PersonalContext.retrieve(question, records: records, mode: .local, now: f.now).ids == [records[1].id])
        #expect(select([records[0]]) == .empty)
        #expect(select(records).ids == [records[1].id])
        var revoked = records
        revoked[1].clearRestoredPermissions()
        #expect(select(revoked) == .empty)
    }
}
