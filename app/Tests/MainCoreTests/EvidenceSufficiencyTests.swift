import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct EvidenceSufficiencyTests {
    @Test func explicitPossessiveSubjectIsNotSubstituted() {
        let name = SearchTerms.Requirements("Как зовут моего хомяка?")
        #expect(!name.permits(SearchTerms(Draft("Мою кошку зовут Снежинка"))))
        #expect(name.permits(SearchTerms(Draft("Моего хомяка зовут Зефир"))))
        let favorite = SearchTerms.Requirements("Какой мой любимый пирог?")
        #expect(!favorite.permits(SearchTerms(Draft("Мой любимый салат — овощной"))))
        #expect(favorite.permits(SearchTerms(Draft("Мой любимый пирог с вишней"))))
    }

    @Test func donorMustBeNamed() {
        let requirement = SearchTerms.Requirements("Кто подарил мне часы?")
        #expect(!requirement.permits(SearchTerms(Draft("На праздник мне подарили часы"))))
        #expect(!requirement.permits(SearchTerms(Draft("Мне подарили часы"))))
        #expect(requirement.permits(SearchTerms(Draft("Мой брат мне подарил часы"))))
        #expect(requirement.permits(SearchTerms(Draft("Часы — подарок от друга"))))
    }

    @Test func otherPersonsActionIsNotOwnersAction() {
        let requirement = SearchTerms.Requirements("Что я выращиваю на даче?")
        #expect(!requirement.permits(SearchTerms(Draft("Моя тетя выращивает персики"))))
        #expect(requirement.permits(SearchTerms(Draft("Я выращиваю персики на даче"))))
        #expect(requirement.permits(SearchTerms(Draft("Моя тетя выращивает персики, я выращиваю груши"))))
    }

    @Test func grammaticalColorFormsAndYoClauseBoundary() {
        let color = SearchTerms.Requirements("Какого цвета коляска?")
        #expect(color.permits(SearchTerms(Draft("Я купил синюю коляску"))))
        #expect(MemoryRanker.clauses("Где лежит книга и на чём добираюсь до работы?").count == 2)
    }
}
