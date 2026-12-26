import Foundation
import MainDomain
import Testing
@testable import MainCore

struct LocalDisplayTests {
    @Test func localDisplayUsesExactFactsAndBoundSourcesNotProviderContext() throws {
        let f = Examples(), scope = UUID()
        var privateFact = Draft("Проверочный проект Орион использует Swift")
        privateFact.sensitivity = .device
        let rows = try f.snapshot([privateFact]).records
        let reply = PersonalContext.localDisplay(.browse("проект Орион"), records: rows, usable: rows, now: f.now)
            .binding(scope: scope, generation: 1, session: nil, localDisplay: true)
        let source = try #require(reply.sources.first)
        #expect(source.localDisplayOnly && source.preview?.contains("Орион") == true)
        #expect(source.resolve(records: rows, owner: rows[0].owner, scope: scope, generation: 1, mode: .local, audience: nil, now: f.now)?.id == rows[0].id)
        #expect(source.resolve(records: rows, owner: rows[0].owner, scope: scope, generation: 1, mode: .gemini, audience: nil, now: f.now) == nil)
        #expect(PersonalContext.retrieve("Какой язык использует Орион?", records: rows, mode: .gemini, now: f.now) == .empty)
        let exact = PersonalContext.localDisplay(.exact(Intent.reference(rows[0])), records: rows, usable: rows, now: f.now)
        #expect(exact.answer.contains(privateFact.text) && exact.sources.count == 1)
        let recall = PersonalContext.localDisplay(.recall("Что ты помнишь о проекте Орион?"), records: rows, usable: rows, now: f.now)
        #expect(recall.sources.count == 1)
        #expect(PersonalContext.localDisplay(.exact(Intent.reference(rows[0])), records: rows, usable: [], now: f.now).sources.isEmpty)
        let missing = PersonalContext.localDisplay(.recall("Что ты помнишь о проекте Орион?"), records: rows, usable: [], now: f.now)
        #expect(missing.sources.isEmpty && missing.answer == PersonalContext.unconfirmedRecall)
    }
}
