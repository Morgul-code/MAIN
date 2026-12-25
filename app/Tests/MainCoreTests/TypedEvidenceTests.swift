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
}
