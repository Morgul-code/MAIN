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

extension DotExactWorkspaceTests {
    @Test func candidateBrowseIsLocalBoundReadOnlyAndNeverArchived() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try await ws.confirm(ws.propose(.init(.remember, data: Draft("Синтетический проект Альфа"))))
        let row=try #require(ws.records.first)
        let cursor=ws.cursor, journal=ws.journal.count
        let reply=ws.candidateMemory("синтетический проект", mode:.local)
        let source=try #require(reply.sources.first)
        #expect(ws.recordForSource(source,mode:.local,audience:nil)?.id==row.id)
        #expect(ws.candidateMemory("проект",mode:.cloud).sources.isEmpty)
        #expect(ws.candidateMemory("проект",mode:.demo).sources.isEmpty)
        #expect(ws.cursor==cursor && ws.journal.count==journal && ws.queue.isEmpty && ws.approval==nil)
        let http=StubHTTP();try http.localCatalog()
        let provider=LocalProvider(endpoint:LocalProvider.origin,http:http);try await provider.check()
        let chat=Dialogue(provider)
        chat.localReply("/поиск синтетический проект",reply.answer,sources:reply.sources)
        #expect(chat.exchanges.last?.contextCount==1)
        #expect(SavedDialogue.eligible(chat,confidential:false).isEmpty)
        chat.draft="/поиск синтетический проект"
        #expect(chat.send()==nil && http.sent.count==1)
        for command in ["/поиск проект", "/сверить проект", "Что ты помнишь о проекте", "Ты отправил письмо?"] {
            #expect(CandidateReader.readOnly(command))
            #expect(!CandidateReader.likely(command))
            do {
                _ = try await CandidateReader.propose(command, using: provider, confidential: false)
                Issue.record("Read-only command reached the proposal provider")
            } catch let error as DomainError { #expect(error == .forbidden) }
        }
        #expect(http.sent.count==1)
        var grants=Grants();grants.blockedContext=[try #require(row.current?.category)]
        try ws.allow(grants)
        #expect(ws.candidateMemory("проект",mode:.local).sources.isEmpty)
        #expect(ws.recordForSource(source,mode:.local,audience:nil)==nil)
        try ws.allow(Grants())
        #expect(ws.recordForSource(source,mode:.local,audience:nil)==nil)
        await ws.offline()
        #expect(ws.candidateMemory("проект",mode:.local).sources.isEmpty)
    }
}
