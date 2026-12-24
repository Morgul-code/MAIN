import Foundation
import MainDomain
import MainStore
import Testing
@testable import MainCore

struct Lab {
    let dir = URL.temporaryDirectory.appendingPathComponent("main-lab-" + UUID().uuidString)
    let keys = ProfileKeys()
    var access: Bootstrap { Bootstrap(key: keys.service) }
    var data: URL { dir.appendingPathComponent("server") }
    func clean() { try? FileManager.default.removeItem(at: dir) }
    func sign(_ operation: Mutation, state: Snapshot? = nil, now: Date = Date()) throws -> Approved {
        let proposal = try PolicyEngine.review(operation, snapshot: state ?? Snapshot(owner: keys.owner),
                                               grants: Grants(), now: now)
        return try Approved(proposal, key: keys.service)
    }
    func server() -> DevServer {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return DevServer(binary: root.appendingPathComponent(".build/debug/MAINServer"),
                         directory: data, key: keys.service)
    }
    @MainActor func workspace(_ server: any ServerConnection, client: String = "client") throws -> Workspace {
        try Workspace(directory: dir.appendingPathComponent(client), keys: keys, server: server)
    }
}

struct StoreTests {
    @Test func ownerSessionAndPermissions() throws {
        let lab = Lab(), other = ProfileKeys()
        defer { lab.clean() }
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access)
        let value = try lab.sign(Mutation(.remember, data: Draft("Синтетическая запись")))
        #expect(db.handle(Request(.commit(value), access: access, session: UUID())).issue == .forbidden)
        #expect(db.handle(Request(.changes(since: 0), access: access, owner: other.owner)).issue == .forbidden)
        let disabled = Bootstrap(key: lab.keys.service, grants: Grants(memory: false))
        let limited = try Repository(directory: lab.data, access: disabled)
        #expect(limited.handle(Request(.commit(value), access: disabled)).issue == .forbidden)
        #expect(db.handle(Request(.changes(since: 0), access: access)).snapshot?.records.isEmpty == true)
        #expect(db.handle(Request(.commit(value), access: access)).committed == true)
        let next = Bootstrap(key: other.service)
        let isolated = try Repository(directory: lab.data, access: next)
        #expect(isolated.handle(Request(.changes(since: 0), access: next)).snapshot?.records.isEmpty == true)
        #expect(isolated.handle(Request(.commit(value), access: next)).issue == .forbidden)
    }

    @Test func replayExpiryAndConflict() throws {
        let lab = Lab(), op = Mutation(.createTask, data: Draft("Заказать макет", kind: .task))
        defer { lab.clean() }
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access)
        func call(_ route: Request.Route) -> Response { db.handle(Request(route, access: access)) }
        let expired = try lab.sign(op, now: Date().addingTimeInterval(-70))
        #expect(call(.commit(expired)).issue == .expired)
        let approved = try lab.sign(op)
        #expect(call(.commit(approved)).committed == true)
        #expect(call(.commit(approved)).committed == true)
        let replaced = Mutation(.createTask, data: Draft("Другая", kind: .task), id: op.id)
        #expect(try call(.commit(lab.sign(replaced))).issue == .conflict)
        let base = try #require(call(.changes(since: 0)).snapshot)
        #expect(base.records.count == 1 && base.events.count == 1)
        let done = Mutation(.editTask, data: Draft("Новый макет", kind: .task), existing: base.records.first)
        #expect(try call(.commit(lab.sign(done, state: base))).committed == true)
        let stale = Mutation(.removeTask, existing: base.records.first)
        #expect(try call(.commit(lab.sign(stale, state: base))).issue == .conflict)
        #expect(call(.changes(since: 1)).snapshot?.records.first?.revision == 2)
        #expect(call(.changes(since: 2)).snapshot?.records.isEmpty == true)
    }

    @Test func backupRestoreEncryptedAndNoOverwrite() throws {
        let lab = Lab(), marker = "Synthetic-" + UUID().uuidString
        defer { lab.clean() }
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access)
        let signed = try lab.sign(.init(.remember, data: Draft(marker)))
        #expect(db.handle(Request(.commit(signed), access: access)).committed == true)
        #expect(db.handle(Request(.backup, access: access)).committed == true)
        #expect(db.handle(Request(.restore, access: access)).issue == .forbidden)
        let folder = lab.dir.appendingPathComponent("restore")
        try ProtectedFiles.prepare(folder)
        for file in try FileManager.default.contentsOfDirectory(at: lab.data, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).range(of: Data(marker.utf8)) == nil)
            if file.pathExtension == "mainbackup" {
                try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
            }
        }
        let restored = try Repository(directory: folder, access: access)
        #expect(restored.handle(Request(.restore, access: access)).snapshot?.records.first?.current?.text == marker)
        let tag = try lab.keys.service.fingerprint(signed.operation)
        #expect(restored.handle(Request(.receipt(signed.operation.id, tag: tag), access: access)).committed == true)
        #expect(restored.handle(Request(.receipt(signed.operation.id, tag: Data()), access: access)).issue == .conflict)
    }

    @MainActor @Test func realServerRestartAndDelete() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let server = lab.server(), first = try lab.workspace(server)
        await first.sync()
        try #require(first.connected)
        let item = try first.propose(.init(.remember, data: Draft("Лазурный маркер")))
        let result = try await first.confirm(item)
        #expect(result == .saved)
        await first.offline()
        let next = try lab.workspace(server)
        await next.sync()
        let old = try #require(next.records.first)
        let edit = try next.propose(.init(.revise, data: Draft("Синий маркер"), existing: old))
        try await next.confirm(edit)
        let updated = try #require(next.records.first)
        #expect(updated.history.count == 2 && updated.current?.text == "Синий маркер")
        let remove = try next.propose(.init(.forget, existing: updated))
        try await next.confirm(remove)
        #expect(next.records.isEmpty)
        let changes = try await server.call(.changes(since: 2))
        #expect(changes.snapshot?.records.first?.deleted == true)
        #expect(changes.snapshot?.records.first?.history.isEmpty == true)
        await server.disconnect()
    }

    @MainActor @Test func offlineDurabilityAndReconnection() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let server = lab.server(), first = try lab.workspace(server)
        let create = try first.propose(.init(.createTask, data: Draft("Макет", kind: .task)))
        let outcome = try await first.confirm(create)
        #expect(outcome == .queued && first.queue.count == 1)
        let next = try lab.workspace(server)
        #expect(next.records.count == 1 && next.usableRecords.isEmpty)
        await next.sync()
        #expect(next.queue.count == 1 && next.connected)
        await next.sync(submit: true)
        #expect(next.queue.isEmpty && next.records.count == 1 && next.usableRecords.count == 1)
        await next.offline()
    }

    @MainActor @Test func deviceIsolationAndArchive() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let server = lab.server(), ws = try lab.workspace(server)
        await ws.sync()
        var hidden = Draft("Device-" + UUID().uuidString)
        hidden.sensitivity = .device
        let proof = try ws.propose(.init(.remember, data: hidden))
        let result = try await ws.confirm(proof)
        #expect(result == .device && ws.queue.isEmpty)
        let remote = try await server.call(.changes(since: 0))
        #expect(remote.snapshot?.records.isEmpty == true)
        try ws.exportProfile()
        #expect(try await ws.readProfile().map(\.draft) == [hidden])
        try await ws.confirm(ws.propose(.init(.forget, existing: ws.records[0])))
        #expect(ws.records.isEmpty)
        for file in try FileManager.default.contentsOfDirectory(at: lab.dir.appendingPathComponent("client"), includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).range(of: Data(hidden.text.utf8)) == nil)
        }
        #expect(throws: DomainError.damaged) {
            try Workspace(directory: lab.dir.appendingPathComponent("client"), keys: ProfileKeys(), server: server)
        }
        await server.disconnect()
    }
}
