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
}
