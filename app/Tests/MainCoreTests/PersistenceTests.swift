import Foundation
import MainDomain
import MainStore
import SQLite3
import Testing
@testable import MainCore

struct PersistenceTests {
    @Test func incompatibleSchemaLeavesDatabaseIntact() throws {
        let lab = Lab()
        defer { lab.clean() }
        try ProtectedFiles.prepare(lab.data)
        let file = lab.data.appendingPathComponent("main.sqlite")
        var handle: OpaquePointer?
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        try #require(sqlite3_exec(handle, "PRAGMA user_version=9", nil, nil, nil) == SQLITE_OK)
        try #require(sqlite3_close(handle) == SQLITE_OK)
        let before = try Data(contentsOf: file)
        #expect(throws: DomainError.damaged) { try Repository(directory: lab.data, access: lab.access) }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func isolatedOwnerAndWrongKeyCannotReadSameIdentifier() throws {
        let lab = Lab()
        defer { lab.clean() }
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access)
        var hidden = Draft("Пробная запись")
        hidden.sensitivity = .device
        let device = try lab.sign(.init(.remember, data: hidden))
        #expect(db.handle(Request(.commit(device), access: access)).issue == .forbidden)
        let op = try lab.sign(.init(.remember, data: Draft("Синтетическое содержимое")))
        #expect(db.handle(Request(.commit(op), access: access)).committed == true)
        let other = Bootstrap(key: ProfileKeys(owner: lab.keys.owner).service)
        let wrong = try Repository(directory: lab.data, access: other)
        #expect(wrong.handle(Request(.changes(since: 0), access: other)).issue == .damaged)
        #expect(db.handle(Request(.changes(since: 0), access: access)).snapshot?.records.count == 1)
    }

    @Test func filePermissionsAndDamagedReplicaRemainClosed() async throws {
        let lab = Lab()
        defer { lab.clean() }
        try await checkReplica(lab)
    }

    @MainActor private func checkReplica(_ lab: Lab) async throws {
        let server = lab.server(), ws = try lab.workspace(server)
        await ws.sync()
        try #require(ws.connected)
        await ws.offline()
        let file = lab.dir.appendingPathComponent("client/replica.sealed")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 1
        try ProtectedFiles.write(bytes, to: file)
        #expect(throws: DomainError.damaged) { try lab.workspace(server) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func unknownActionAndInvalidTransportFramesRejected() throws {
        let op = Mutation(.remember, data: Draft("Тестовая строка"))
        let body = try String(decoding: Codec.encode(op), as: UTF8.self)
        let unsupported = body.replacingOccurrences(of: op.verb.rawValue, with: "Неподдерживаемая операция")
        #expect(throws: DomainError.damaged) { try Codec.decode(Mutation.self, Data(unsupported.utf8)) }
        for header in [[UInt8](repeating: 0, count: 4), [UInt8](repeating: 255, count: 4)] {
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data(header))
            try pipe.fileHandleForWriting.close()
            #expect(throws: DomainError.invalid) {
                try Packet.receive(Request.self, from: pipe.fileHandleForReading, timeout: 100)
            }
        }
    }

    @Test func auditRetentionIsBoundedAndOldEventsDrop() {
        var state = Snapshot(owner: UUID())
        let op = Mutation(.remember, data: Draft("Тест"))
        let oldest = Audit(op, .cancelled)
        state.log(oldest)
        for _ in 0..<200 { state.log(Audit(op, .denied)) }
        #expect(state.events.count == 200 && state.events.allSatisfy { $0.id != oldest.id })
    }
}
