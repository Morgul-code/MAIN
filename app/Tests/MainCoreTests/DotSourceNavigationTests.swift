import Foundation
import MainDomain
import Testing
@testable import MainCore

struct DotSourceNavigationTests {
    @Test func provenanceRequiresLiveWorkspaceGenerationAndPermission() throws {
        let f = Examples()
        let scope = UUID()
        let account = String(repeating: "a", count: 64)
        var draft = Draft("Семинар по физике во вторник")
        draft.audience = account
        draft.review = f.now.addingTimeInterval(60)
        let rows = try f.snapshot([draft]).records
        let owner = try #require(rows.first?.owner)
        let local = PersonalContext.retrieve("Когда семинар?", records: rows, mode: .local, now: f.now)
        let unbound = try #require(local.sources.first)
        func resolve(_ source: PersonalContext.Source, _ records: [Record] = rows,
                     _ destination: Mode = .local, _ audience: String? = nil,
                     _ instance: UUID = scope, _ generation: Int = 1, _ time: Date = f.now,
                     _ session: UUID? = nil) -> Record? {
            source.resolve(records: records, owner: owner, scope: instance, generation: generation,
                           mode: destination, audience: audience, session: session, now: time)
        }
        let source = try #require(local.bindingSources(scope: scope, generation: 1).sources.first)
        #expect(resolve(unbound) == nil)
        #expect(resolve(source)?.id == rows[0].id)
        #expect(resolve(source, rows, .local, nil, UUID()) == nil)
        #expect(resolve(source, rows, .local, nil, scope, 2) == nil)
        #expect(resolve(source, rows, .local, nil, scope, 1, f.now.addingTimeInterval(61)) == nil)
        #expect(resolve(source, rows, .demo) == nil)
        #expect(resolve(source, rows, .cloud, account) == nil)
        #expect(resolve(source, []) == nil)
        #expect(resolve(source, rows + rows) == nil)
        let otherOwner = try Examples().snapshot([draft]).records
        #expect(resolve(source, otherOwner) == nil)
        var revoked = rows
        revoked[0].clearRestoredPermissions()
        #expect(resolve(source, revoked) == nil)
        revoked = rows
        revoked[0].revision += 1
        #expect(resolve(source, revoked) == nil)
        revoked = rows
        revoked[0].history = []
        #expect(resolve(source, revoked) == nil)

        let cloud = PersonalContext.retrieve("Когда семинар?", records: rows, mode: .cloud,
                                             audience: account, now: f.now)
        let session = UUID()
        let cloudSource = try #require(cloud.bindingSources(scope: scope, generation: 1, session: session).sources.first)
        #expect(resolve(cloudSource, rows, .cloud, account, scope, 1, f.now, session)?.id == rows[0].id)
        #expect(resolve(cloudSource, rows, .cloud, String(repeating: "b", count: 64), scope, 1, f.now, session) == nil)
        #expect(resolve(cloudSource, rows, .cloud, nil, scope, 1, f.now, session) == nil)
        #expect(resolve(cloudSource, rows, .cloud, account, scope, 1, f.now, UUID()) == nil)
        #expect(resolve(cloudSource, rows, .cloud, account) == nil)
        #expect(!cloud.payload.contains(scope.uuidString) && !cloud.payload.contains(account) &&
                !cloud.payload.contains(session.uuidString))
        let smokeRows = try f.snapshot([Draft("Тестовый проект «Орион»")]).records
        let smoke = PersonalContext.retrieve("Тестовый проект Орион", records: smokeRows, mode: .local, now: f.now)
        #expect(smoke.sources.first?.id == smokeRows.first?.id && smoke.sources.count == 1)
    }

    @MainActor @Test func workspaceSourceCannotBeReusedAfterRevocationOrReconnect() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try await ws.confirm(ws.propose(.init(.remember, data: Draft("Семинар по физике во вторник"))))
        let context = try #require(await ws.evidence("Когда семинар?", mode: .local, audience: nil,
                                                    session: nil, useVectors: false, isCurrent: { true }))
        let source = try #require(context.sources.first)
        let cursor = ws.cursor, journal = ws.journal.count
        #expect(ws.recordForSource(source, mode: .local, audience: nil)?.id == source.id)
        #expect(ws.cursor == cursor && ws.journal.count == journal && ws.queue.isEmpty && ws.approval == nil)
        var grants = Grants()
        grants.blockedContext = [try #require(ws.record(source.id)?.current?.category)]
        try ws.allow(grants)
        #expect(ws.recordForSource(source, mode: .local, audience: nil) == nil)
        try ws.allow(Grants())
        #expect(ws.recordForSource(source, mode: .local, audience: nil) == nil)
        let fresh = try #require(await ws.evidence("Когда семинар?", mode: .local, audience: nil,
                                                  session: nil, useVectors: false, isCurrent: { true }))
        let renewed = try #require(fresh.sources.first)
        let row = try #require(ws.recordForSource(renewed, mode: .local, audience: nil))
        #expect(row.id == renewed.id)
        var changed = try #require(row.current)
        changed.text = "Семинар по физике в четверг"
        let edit = Mutation(.revise, data: changed, existing: row)
        _ = try ws.propose(edit)
        #expect(ws.recordForSource(renewed, mode: .local, audience: nil) == nil)
        try ws.cancel()
        #expect(ws.recordForSource(renewed, mode: .local, audience: nil)?.id == renewed.id)
        try await ws.confirm(ws.propose(.init(.revise, data: changed, existing: row)))
        #expect(ws.recordForSource(renewed, mode: .local, audience: nil) == nil)
        let current = try #require(await ws.evidence("Когда семинар?", mode: .local, audience: nil,
                                                    session: nil, useVectors: false, isCurrent: { true }))
        let revised = try #require(current.sources.first)
        #expect(ws.recordForSource(revised, mode: .local, audience: nil)?.revision == 2)
        await ws.offline()
        #expect(ws.recordForSource(revised, mode: .local, audience: nil) == nil)
        let reopened = try lab.workspace(lab.server())
        await reopened.sync()
        #expect(reopened.record(revised.id) != nil)
        #expect(reopened.recordForSource(revised, mode: .local, audience: nil) == nil)
        await reopened.offline()
    }
}
