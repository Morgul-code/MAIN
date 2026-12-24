import Foundation
import Security
import MainDomain
import MainStore
import Testing
@testable import MainCore

private actor LostReply: ServerConnection {
    let server: DevServer
    private(set) var commits = 0

    init(_ server: DevServer) { self.server = server }
    func configure(_ grants: Grants) async { await server.configure(grants) }
    func disconnect() async { await server.disconnect() }
    func call(_ route: Request.Route) async throws -> Response {
        let response = try await server.call(route)
        if case .commit = route {
            commits += 1
            if commits == 1 { throw DomainError.unavailable }
        }
        return response
    }
}

@MainActor struct SafetyTests {
    @Test func approvalBindingExpiryDenialAndJournal() async throws {
        let lab = Lab(), marker = "Synthetic-" + UUID().uuidString
        defer { lab.clean() }
        let server = lab.server(), ws = try lab.workspace(server)
        await ws.sync()
        try #require(ws.connected)
        let op = Mutation(.remember, data: Draft(marker))
        let cancelled = try ws.propose(op)
        try ws.cancel()
        await #expect(throws: DomainError.forbidden) { try await ws.confirm(cancelled) }
        let pending = try ws.propose(op)
        let bytes = try Codec.encode(pending)
        let forged = try Codec.decode(Approval.self, Data(String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: marker, with: "Changed").utf8))
        await #expect(throws: DomainError.forbidden) { try await ws.confirm(forged) }
        let expired = try ws.propose(op)
        await #expect(throws: DomainError.expired) { try await ws.confirm(expired, now: expired.expires) }
        let revoked = try ws.propose(op)
        try ws.allow(Grants(memory: false))
        await #expect(throws: DomainError.forbidden) { try await ws.confirm(revoked) }
        #expect(throws: DomainError.forbidden) { try ws.propose(op) }
        await ws.sync()
        #expect(ws.journal.map(\.result).contains(.expired))
        #expect(ws.journal.filter { $0.result == .denied }.count == 3)
        #expect(ws.journal.contains { $0.result == .cancelled })
        #expect(try Codec.encode(ws.journal).range(of: Data(marker.utf8)) == nil)
        #expect(ws.records.isEmpty && ws.queue.isEmpty)
        let refused = try await server.call(.commit(lab.sign(op)))
        #expect(refused.issue == .forbidden)
        await ws.offline()
    }

    @Test func serverRejectsAlteredBodyAndWrongKind() throws {
        let lab = Lab(), access = lab.access
        defer { lab.clean() }
        let db = try Repository(directory: lab.data, access: access)
        let good = try lab.sign(.init(.remember, data: Draft("TestOnlyValue")))
        let body = try Codec.encode(good)
        let changed = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "TestOnlyValue", with: "Replacement")
        let forged = try Codec.decode(Approved.self, Data(changed.utf8))
        #expect(db.handle(Request(.commit(forged), access: access)).issue == .forbidden)
        #expect(throws: DomainError.invalid) { try lab.sign(.init(.createTask, data: Draft("Не задача"))) }
        #expect(throws: DomainError.invalid) { try lab.sign(.init(.remember, data: Draft("Образец", kind: .task))) }
        #expect(db.handle(Request(.changes(since: 0), access: access)).snapshot?.records.isEmpty == true)
    }

    @Test func twoClientsConflictThenDiscardAndDelete() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let one = try lab.workspace(lab.server()), two = try lab.workspace(lab.server(), client: "other")
        await one.sync()
        try await one.confirm(one.propose(.init(.remember, data: Draft("Встреча в среду"))))
        await two.sync()
        let old = try #require(two.records.first)
        await two.offline()
        let local = try two.propose(.init(.revise, data: Draft("Встреча в пятницу"), existing: old))
        try await two.confirm(local)
        try await one.confirm(one.propose(.init(.revise, data: Draft("Встреча в четверг"), existing: old)))
        await two.sync(submit: true)
        #expect(two.queue.first?.issue == .conflict && two.usableRecords.isEmpty)
        #expect(two.record(old.id)?.current?.text == "Встреча в четверг")
        #expect(two.journal.contains { $0.result == .conflict })
        #expect(throws: DomainError.pending) { try two.reconsider(local.operation.id) }
        try await two.discard(local.operation.id)
        #expect(two.queue.isEmpty && two.usableRecords.first?.revision == 2)
        try await one.confirm(one.propose(.init(.forget, existing: one.record(old.id))))
        await two.sync()
        #expect(two.records.isEmpty && two.usableRecords.isEmpty)
        await one.offline()
        await two.offline()
    }

    @Test func expiredQueueRequiresFreshApprovalAndRetainsOtherWrite() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let oldTime = Date().addingTimeInterval(-120)
        let op = Mutation(.remember, data: Draft("Синтетическое событие"))
        try await ws.confirm(ws.propose(op, now: oldTime), now: oldTime)
        let newer = Mutation(.createTask, data: Draft("Подготовить макет", kind: .task))
        try await ws.confirm(ws.propose(newer))
        await ws.sync()
        #expect(ws.queue.count == 2 && ws.records.count == 1 && ws.usableRecords.isEmpty)
        #expect(ws.queue.first?.issue == .expired)
        try ws.reconsider(op.id)
        try ws.cancel()
        #expect(ws.queue.count == 2)
        try ws.reconsider(op.id)
        let approval = try #require(ws.approval)
        #expect(approval.operation == op)
        let delivery = try await ws.confirm(approval)
        #expect(delivery == .saved && ws.records.count == 2 && ws.queue.first?.id == newer.id)
        try await ws.discard(newer.id)
        #expect(ws.queue.isEmpty && ws.records.count == 1 && ws.usableRecords.first?.id == op.target)
        await ws.offline()
    }

    @Test func uncertainResultUsesReceiptWithoutReplay() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let connection = LostReply(lab.server())
        let ws = try lab.workspace(connection)
        await ws.sync()
        let proof = try ws.propose(.init(.createTask, data: Draft("Проверить макет", kind: .task)))
        let delivery = try await ws.confirm(proof)
        #expect(delivery == .queued && ws.queue.count == 1 && !ws.connected)
        let restored = try lab.workspace(connection)
        await restored.sync(submit: true, now: proof.expires.addingTimeInterval(10))
        let count = await connection.commits
        #expect(count == 1 && restored.queue.isEmpty && restored.records.count == 1)
        #expect(restored.journal.filter { $0.result == .committed }.count == 1)
        await restored.offline()
    }

    @Test func revokedQueuedCategoryCannotResumeSilently() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        var draft = Draft("Пробная запись")
        draft.category = .projects
        let op = Mutation(.remember, data: draft)
        try await ws.confirm(ws.propose(op))
        var grants = Grants()
        grants.blockedWrites = [.projects]
        try ws.allow(grants)
        await ws.sync(submit: true)
        #expect(ws.records.isEmpty && ws.queue.first?.issue == .forbidden)
        #expect(throws: DomainError.forbidden) { try ws.reconsider(op.id) }
        grants.blockedWrites = []
        grants.blockedContext = [.projects]
        try ws.allow(grants)
        await ws.sync(submit: true)
        #expect(ws.records.isEmpty && ws.queue.first?.issue == .forbidden)
        try ws.reconsider(op.id)
        let approved = try #require(ws.approval)
        try await ws.confirm(approved)
        #expect(ws.records.count == 1 && ws.usableRecords.isEmpty)
        let restored = try lab.workspace(lab.server())
        await restored.sync()
        #expect(restored.grants == grants && restored.usableRecords.isEmpty)
        try restored.allow(Grants())
        #expect(restored.usableRecords.count == 1)
        await restored.offline()
        await ws.offline()
    }

    @Test func realIsolatedKeychainAndMissingKey() throws {
        let service = "local.main.temporary." + UUID().uuidString
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                     kSecAttrAccount: "development", kSecAttrSynchronizable: false]
        defer { SecItemDelete(query as CFDictionary) }
        #expect(throws: DomainError.storage) { try ProfileVault.open(service: service, create: false) }
        let first = try ProfileVault.open(service: service, create: true)
        let second = try ProfileVault.open(service: service, create: false)
        #expect(first.owner == second.owner && first.scoped("test") == second.scoped("test"))
        #expect(first.scoped("test") != first.service.material)
        #expect(SecItemDelete(query as CFDictionary) == errSecSuccess)
        #expect(throws: DomainError.storage) { try ProfileVault.open(service: service, create: false) }
    }
}
