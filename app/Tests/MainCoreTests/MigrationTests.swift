import CryptoKit
import Foundation
import MainDomain
import MainStore
import SQLite3
import Testing
@testable import MainCore

@MainActor struct MigrationTests {
    nonisolated static var m2: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return root.appendingPathComponent(".build/m2/MAIN.app/Contents/Helpers/MAINServer")
    }

    private func version(_ dir: URL) throws -> Int32 {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(dir.appendingPathComponent("main.sqlite").path, &db,
                                     SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        return sqlite3_column_int(stmt, 0)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: m2.path)))
    func realM2UpgradePreservesVersionsReceiptsTombstonesAndLegacyBackup() async throws {
        let digest = SHA256.hash(data: try Data(contentsOf: Self.m2)).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "cb738a3e216efec7563ba378cc53a4ea9a2b41963d79964ee2aa5f661b1c0407")
        let lab = Lab()
        defer { lab.clean() }
        let old = DevServer(binary: Self.m2, directory: lab.data, key: lab.keys.service)
        var draft = Draft("Проверить модель", kind: .task)
        draft.booking = Booking(35)
        let task = Mutation(.createTask, data: draft)
        let fact = Mutation(.remember, data: Draft("Синтетическая запись M2"))
        for op in [task, fact] {
            let committed = try await old.call(.commit(lab.sign(op)))
            try #require(committed.committed == true)
        }
        let response = try await old.call(.changes(since: 0))
        let base = try #require(response.snapshot)
        draft.booking = Booking(40)
        let edit = Mutation(.editTask, data: draft, existing: base.record(task.target))
        let forget = Mutation(.forget, existing: base.record(fact.target))
        for op in [edit, forget] {
            let committed = try await old.call(.commit(lab.sign(op, state: base)))
            try #require(committed.committed == true)
        }
        let backup = try await old.call(.backup)
        try #require(backup.committed == true)
        await old.disconnect()
        #expect(try version(lab.data) == 1)
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access)
        #expect(try version(lab.data) == 2)
        let raw = db.handle(Request(.previewBackup, access: access))
        let state = try #require(raw.snapshot)
        #expect(state.cursor == 4 && state.record(task.target)?.history.count == 2)
        #expect(state.record(fact.target)?.deleted == true && state.record(task.target)?.current == draft)
        let tag = try lab.keys.service.fingerprint(edit)
        #expect(db.handle(Request(.receipt(edit.id, tag: tag), access: access)).committed == true)
        let device = DeviceIdentity(owner: lab.keys.owner)
        try db.enroll(device.registration(grants: Grants(), expires: Date().addingTimeInterval(3600)))
        let hello = try db.handleDevice(device.sign(.changes(since: 0), epoch: nil))
        #expect(hello.snapshot?.records == state.records)
        let delta = try db.handleDevice(device.sign(.changes(since: 3), epoch: hello.epoch))
        #expect(delta.snapshot?.records.map(\.id) == [fact.target])
        let newOp = Mutation(.remember, data: Draft("Новая версия"))
        let proof = try PolicyEngine.review(newOp, snapshot: state, grants: Grants())
        #expect(try db.handleDevice(device.sign(.commit(proof), epoch: hello.epoch)).committed == true)
        let reopened = try Repository(directory: lab.data, access: access)
        let updated = reopened.handle(Request(.changes(since: 0), access: access))
        #expect(updated.epoch == hello.epoch && updated.snapshot?.cursor == 5)
        #expect(updated.snapshot?.record(task.target)?.history.count == 2)
    }

    @Test func failedMigrationRollsBackSchema() throws {
        let lab = Lab()
        defer { lab.clean() }
        try ProtectedFiles.prepare(lab.data)
        var db: OpaquePointer?
        try #require(sqlite3_open(lab.data.appendingPathComponent("main.sqlite").path, &db) == SQLITE_OK)
        let fixture = "CREATE TABLE devices(test TEXT); PRAGMA user_version=1;"
        try #require(sqlite3_exec(db, fixture, nil, nil, nil) == SQLITE_OK)
        try #require(sqlite3_close(db) == SQLITE_OK)
        #expect(throws: DomainError.storage) { try Repository(directory: lab.data, access: lab.access) }
        #expect(try version(lab.data) == 1)
        var verify: OpaquePointer?
        try #require(sqlite3_open(lab.data.appendingPathComponent("main.sqlite").path, &verify) == SQLITE_OK)
        defer { sqlite3_close(verify) }
        #expect(sqlite3_exec(verify, "SELECT * FROM epochs", nil, nil, nil) == SQLITE_ERROR)
    }

    @Test func replacementDatabaseCannotReceivePreviousOutbox() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let first = try lab.workspace(lab.server())
        await first.sync()
        try #require(first.connected)
        await first.offline()
        let edit = try first.propose(.init(.remember, data: Draft("Была в очереди")))
        try await first.confirm(edit)
        let replacement = DevServer(binary: await lab.server().binary,
                                    directory: lab.dir.appendingPathComponent("new"), key: lab.keys.service)
        let client = try lab.workspace(replacement)
        await client.sync(submit: true)
        #expect(client.issue == .epoch && !client.connected && client.queue.count == 1)
        #expect(client.usableRecords.isEmpty)
        await replacement.expect(epoch: nil)
        let state = try await replacement.call(.changes(since: 0))
        #expect(state.snapshot?.records.isEmpty == true)
        await replacement.disconnect()
    }
}
