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
