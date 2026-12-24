import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct DeterministicInflectionTests {
    @Test func commonInflectionsAndExactIdentifiers() {
        for (base, variant) in [("караван", "караваном"), ("папирус", "папируса"),
                                ("крепость", "крепости"), ("мастерская", "мастерской"),
                                ("сапфир", "сапфире"), ("балкон", "балкона"), ("гранит", "гранита")] {
            #expect(SearchTerms.tokens(base) == SearchTerms.tokens(variant), "\(base) / \(variant)")
        }
        #expect(SearchTerms.tokens("предпочитаю") == SearchTerms.tokens("предпочитать"))
        #expect(SearchTerms.tokens("Node24 2058") == ["node24", "2058"])
        #expect(SearchTerms.tokens("сапфир") != SearchTerms.tokens("сапог"))
    }

    @Test func inflectedNamedSubjectDisambiguatesMeetings() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Совещание проекта Сапфир в понедельник"),
                                   Draft("Встреча проекта Каштан в четверг")]).records
        let actual = PersonalContext.retrieve("Когда созвон Сапфира?", records: rows, mode: .local, now: f.now)
        #expect(actual.ids == [rows[0].id] && actual.clarification == nil)
        let ambiguous = PersonalContext.retrieve("Когда встреча проекта?", records: rows, mode: .local, now: f.now)
        #expect(ambiguous.clarification != nil && ambiguous.ids.isEmpty)
    }

    @Test func preferenceVerbIsNotEvidenceForUnrelatedObject() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Я предпочитаю льняные рубашки")]).records
        #expect(PersonalContext.retrieve("Какие перчатки я предпочитаю?", records: rows, mode: .local, now: f.now) == .empty)
        #expect(PersonalContext.retrieve("Какие рубашки я предпочитаю?", records: rows, mode: .local, now: f.now).ids == [rows[0].id])
    }

    @Test func monthQuestionRequiresMonthEvidence() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Встреча Тополь назначена на пятницу"),
                                   Draft("Встреча команды Ландыш запланирована в августе")]).records
        let result = PersonalContext.retrieve("На какой месяц назначена встреча Ландыша?", records: rows, mode: .local, now: f.now)
        #expect(result.ids == [rows[1].id])
    }

    @Test func inflectionNeverExpandsAudienceEligibility() throws {
        let f = Examples()
        let registration = String(repeating: "b", count: 64)
        var shared = Draft("Планерка проекта Сапфир в четверг")
        shared.audience = registration
        var local = Draft("Сапфир обсуждаем на ноутбуке")
        local.sensitivity = .device
        let rows = try f.snapshot([shared, local]).records
        let question = "Когда встреча Сапфира?"
        let onDevice = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(Set(onDevice.ids) == Set(rows.map(\.id)))
        let cloud = PersonalContext.retrieve(question, records: rows, mode: .cloud, audience: registration, now: f.now)
        #expect(cloud.ids == [rows[0].id])
        #expect(!cloud.payload.contains("ноутбуке"))
    }
}
