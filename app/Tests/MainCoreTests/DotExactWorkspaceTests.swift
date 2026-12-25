import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotExactWorkspaceTests {
    @Test func explicitLookupIsBoundToCurrentPermissionAndNeverPersistedAsDialogue() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try await ws.confirm(ws.propose(.init(.remember, data: Draft("Синтетическая запись сверки"))))
        let row = try #require(ws.records.first)
        let ref = Intent.reference(row)
        let cursor = ws.cursor, journal = ws.journal.count
        let first = ws.exactMemory(ref, mode: .local, audience: nil, session: nil)
        let source = try #require(first.sources.first)
        #expect(ws.recordForSource(source, mode: .local, audience: nil)?.id == row.id)
        #expect(ws.cursor == cursor && ws.journal.count == journal && ws.queue.isEmpty)
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let chat = Dialogue(provider)
        chat.localReply("/сверить " + ref, first.answer, sources: first.sources)
        #expect(chat.exchanges.last?.contextCount == 1)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        chat.draft = "/сверить " + ref
        #expect(chat.send() == nil && http.sent.count == 1)
        var grants = Grants()
        grants.blockedContext = [try #require(row.current?.category)]
        try ws.allow(grants)
        #expect(ws.exactMemory(ref, mode: .local, audience: nil, session: nil).sources.isEmpty)
        #expect(ws.recordForSource(source, mode: .local, audience: nil) == nil)
        try ws.allow(Grants())
        await ws.offline()
        #expect(ws.exactMemory(ref, mode: .local, audience: nil, session: nil).sources.isEmpty)
        #expect(ws.recordForSource(source, mode: .local, audience: nil) == nil)
    }
}
