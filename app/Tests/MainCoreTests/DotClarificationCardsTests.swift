import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotClarificationCardsTests {
    @Test func conflictOffersOnlyPermittedLocalCardsWithoutEvidencePayload() throws {
        let f = Examples()
        let account = String(repeating: "a", count: 64)
        var drafts = ["Стендап во вторник","Стендап в среду","Стендап в четверг",
                      "Стендап в пятницу","Стендап в субботу"].map { text in
            var d = Draft(text)
            d.topic = "Планёрка"
            return d
        }
        drafts[0].audience = account
        drafts[1].audience = account
        var blocked = Draft("Стендап в воскресенье")
        blocked.topic = "Планёрка"
        blocked.localContext = false
        let rows = try f.snapshot(drafts + [blocked]).records
        let q = "Когда планёрка?"
        let conflict = PersonalContext.retrieve(q, records: rows, mode: .local, now: f.now)
        #expect(conflict.clarification?.contains("первые четыре") == true)
        #expect(conflict.ids.isEmpty && conflict.payload.isEmpty && conflict.sources.count == 4)
        #expect(conflict.sources.allSatisfy { $0.preview?.contains("Стендап") == true })
        #expect(!conflict.sources.contains { $0.id == rows[5].id })
        let cloud = PersonalContext.retrieve(q, records: rows, mode: .cloud, audience: account, now: f.now)
        #expect(cloud.ids.isEmpty && cloud.payload.isEmpty && cloud.clarification != nil)
        #expect(Set(cloud.sources.map(\.id)) == Set(rows.prefix(2).map(\.id)))
        let bound = cloud.bindingSources(scope: UUID(), generation: 1, session: UUID())
        #expect(bound.sources.count == 2 && bound.payload.isEmpty)
    }

    @Test func normalAnswerDoesNotUseClarificationPreview() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Совещание проекта Сапфир в понедельник"),
                                   Draft("Встреча проекта Каштан в четверг")]).records
        let ambiguity = PersonalContext.retrieve("Когда встреча проекта?", records: rows, mode: .local, now: f.now)
        #expect(ambiguity.ids.isEmpty && ambiguity.payload.isEmpty && ambiguity.clarification != nil)
        #expect(ambiguity.sources.count >= 2 && ambiguity.sources.allSatisfy { $0.preview != nil })
        let exact = PersonalContext.retrieve("Когда созвон Сапфира?", records: rows, mode: .local, now: f.now)
        #expect(exact.ids == [rows[0].id] && exact.clarification == nil)
        #expect(exact.sources.allSatisfy { $0.preview == nil })
    }
    @Test func longSelectedEvidenceNeverBecomesATruncatedModelAssertion() throws {
        let f = Examples()
        let prefix = String(repeating: "На черновой странице записаны вымышленные заметки. ", count: 8)
        let answer = "Семинар по физике во вторник."
        var long = Draft(prefix + answer)
        let account = String(repeating: "a", count: 64)
        long.audience = account
        long.review = f.now.addingTimeInterval(60)
        let rows = try f.snapshot([long, Draft("Кларнет лежит в футляре.")]).records
        #expect(prefix.count > 360)
        let local = PersonalContext.retrieve("Когда семинар по физике?", records: rows, mode: .local, now: f.now)
        #expect(local.ids.isEmpty && local.payload.isEmpty && local.clarification != nil)
        #expect(local.sources.map(\.id) == [rows[0].id])
        let compound = PersonalContext.retrieve("Когда семинар по физике и где кларнет?", records: rows, mode: .local, now: f.now)
        #expect(compound.ids.isEmpty && compound.payload.isEmpty && compound.clarification != nil)
        #expect(Set(compound.sources.map(\.id)) == Set(rows.map(\.id)))
        let cloud = PersonalContext.retrieve("Когда семинар по физике?", records: rows, mode: .cloud, audience: account, now: f.now)
        #expect(cloud.ids.isEmpty && cloud.payload.isEmpty && cloud.clarification != nil)
        #expect(cloud.sources.map(\.id) == [rows[0].id])
        let scope = UUID()
        let bound = local.bindingSources(scope: scope, generation: 1)
        let card = try #require(bound.sources.first)
        let origin = card.resolve(records: rows, owner: rows[0].owner, scope: scope, generation: 1, mode: .local, audience: nil, now: f.now)
        #expect(origin?.current?.text.hasSuffix(answer) == true)
        var revoked = rows
        revoked[0].clearRestoredPermissions()
        #expect(card.resolve(records: revoked, owner: rows[0].owner, scope: scope, generation: 1, mode: .local, audience: nil, now: f.now) == nil)
        #expect(card.resolve(records: rows, owner: rows[0].owner, scope: scope, generation: 1, mode: .local, audience: nil, now: f.now.addingTimeInterval(61)) == nil)
        let short = PersonalContext.retrieve("Где кларнет?", records: rows, mode: .local, now: f.now)
        #expect(short.ids == [rows[1].id] && short.clarification == nil)
        let items = try JSONSerialization.jsonObject(with: Data(short.payload.utf8)) as? [[String: String]]
        #expect(items?.first?["text"] == "Кларнет лежит в футляре.")
    }
    @Test func exactPayloadBoundaryKeepsWholeEvidenceOnly() throws {
        let f = Examples()
        let stem = "Кларнет лежит в футляре."
        for limit in [360, 361] {
            let text = stem + String(repeating: "а", count: limit - stem.count)
            let rows = try f.snapshot([Draft(text)]).records
            let result = PersonalContext.retrieve("Где кларнет?", records: rows, mode: .local, now: f.now)
            if limit == 360 {
                #expect(result.ids == [rows[0].id] && result.clarification == nil)
                let items = try JSONSerialization.jsonObject(with: Data(result.payload.utf8)) as? [[String: String]]
                #expect(items?.first?["text"] == text)
            } else {
                #expect(result.ids.isEmpty && result.payload.isEmpty && result.clarification != nil)
                #expect(result.sources.map(\.id) == [rows[0].id])
            }
        }
    }
    @Test func longAliasKeepsBothProofCardsAndHypothesisKeepsItsCaveat() throws {
        let f = Examples()
        let filler = String(repeating: " На черновой странице записаны вымышленные заметки.", count: 8)
        let rows = try f.snapshot([
            Draft("Мой велосипед называется Комета"),
            Draft("Комета красного цвета." + filler)
        ]).records
        let alias = PersonalContext.retrieve("Какого цвета мой велосипед?", records: rows, mode: .local, now: f.now)
        #expect(alias.ids.isEmpty && alias.payload.isEmpty && alias.clarification != nil)
        #expect(Set(alias.sources.map(\.id)) == Set(rows.map(\.id)))
        var guess = Draft("Планёрка эффективнее утром", kind: .hypothesis)
        guess.confidence = .tentative
        guess.verification = String(repeating: "Сравнить время обсуждений. ", count: 5)
        let hypothesisRows = try f.snapshot([guess]).records
        let result = PersonalContext.retrieve("Когда планёрка?", records: hypothesisRows, mode: .local, now: f.now)
        #expect(result.ids.isEmpty && result.payload.isEmpty && result.clarification != nil)
        #expect(result.sources.map(\.id) == [hypothesisRows[0].id])
        #expect(result.sources.first?.tentative == true)
    }
}
