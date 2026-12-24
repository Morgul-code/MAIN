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
