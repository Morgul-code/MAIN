import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotClarificationWorkspaceTests {
    @Test func clarificationCardsStayLocalAndAreRevoked() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        for text in ["Стендап во вторник", "Стендап в среду"] {
            var d = Draft(text)
            d.topic = "Планёрка"
            try await ws.confirm(ws.propose(.init(.remember, data: d)))
        }
        let q = "Когда планёрка?"
        let context = try #require(await ws.evidence(q, mode: .local, audience: nil, session: nil, useVectors: false, isCurrent: { true }))
        #expect(context.ids.isEmpty && context.payload.isEmpty && context.sources.count == 2)
        let cursor = ws.cursor, journal = ws.journal.count
        for source in context.sources {
            #expect(ws.recordForSource(source, mode: .local, audience: nil)?.id == source.id)
        }
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let chat = Dialogue(provider)
        chat.draft = q
        #expect(chat.send(personal: context) == nil)
        #expect(http.sent.count == 1 && chat.exchanges.last?.localOperation == true)
        #expect(chat.exchanges.last?.sources == context.sources)
        #expect(chat.exchanges.last?.contextCount == 2 && chat.exchanges.last?.receipt == nil)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        #expect(ws.cursor == cursor && ws.journal.count == journal && ws.queue.isEmpty)
        var grants = Grants()
        grants.blockedContext = [.general]
        try ws.allow(grants)
        #expect(context.sources.allSatisfy { ws.recordForSource($0, mode: .local, audience: nil) == nil })
        await ws.offline()
    }

    @Test func cloudAmbiguityNeverConsumesProviderRequest() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        for text in ["Стендап во вторник", "Стендап в среду"] {
            var d = Draft(text)
            d.topic = "Планёрка"
            d.audience = plan.audience
            try await ws.confirm(ws.propose(.init(.remember, data: d)))
        }
        let q = "Когда планёрка?"
        let context = try #require(await ws.evidence(q, mode: .cloud, audience: plan.audience, session: plan.sessionID,
                                                      useVectors: false, isCurrent: { true }))
        #expect(context.ids.isEmpty && context.payload.isEmpty && context.sources.count == 2)
        let chat = Dialogue(plan)
        chat.draft = q
        #expect(chat.send(personal: context) == nil)
        #expect(http.sent.count == 1 && chat.exchanges.last?.localOperation == true)
        #expect(chat.exchanges.last?.sources == context.sources)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        let source = try #require(context.sources.first)
        #expect(ws.recordForSource(source, mode: .cloud, audience: plan.audience, session: plan.sessionID)?.id == source.id)
        try plan.select(0)
        #expect(ws.recordForSource(source, mode: .cloud, audience: plan.audience, session: plan.sessionID) == nil)
        await ws.offline()
    }

}
