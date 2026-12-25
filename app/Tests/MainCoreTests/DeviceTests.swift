import Foundation
import MainDomain
import MainStore
import SQLite3
import Testing
@testable import MainCore

private struct Pair {
    let lab: Lab
    let db: Repository
    let recovery: ServiceKey
    let a, b: DeviceIdentity
    let epoch: UUID

    init(grants: Grants = Grants()) throws {
        let lab = Lab()
        self.lab = lab
        recovery = ProfileKeys(owner: lab.keys.owner).service
        db = try Repository(directory: lab.data, access: lab.access, recoveryKey: recovery)
        a = DeviceIdentity(owner: lab.keys.owner)
        b = DeviceIdentity(owner: lab.keys.owner)
        try db.enroll(a.registration(grants: grants, maintenance: true, expires: Date().addingTimeInterval(3600)))
        try db.enroll(b.registration(grants: Grants(memory: false), expires: Date().addingTimeInterval(3600)))
        let hello = try a.sign(.changes(since: 0), epoch: nil)
        guard let epoch = db.handleDevice(hello).epoch else { throw DomainError.epoch }
        self.epoch = epoch
    }
    func call(_ operation: RemoteOperation, as device: DeviceIdentity? = nil, grants: Grants = Grants()) throws -> Response {
        try db.handleDevice((device ?? a).sign(operation, epoch: epoch, restrictions: grants))
    }
    func proof(_ op: Mutation, now: Date = Date()) throws -> Approval {
        try PolicyEngine.review(op, snapshot: Snapshot(owner: lab.keys.owner), grants: Grants(), now: now)
    }
}

struct DeviceTests {
    @Test func replayPersistsAcrossRestartAndSignatureBindsExactCommand() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        let request = try p.a.sign(.changes(since: 0), epoch: p.epoch)
        #expect(p.db.handleDevice(request).snapshot != nil)
        let restarted = try Repository(directory: p.lab.data, access: p.lab.access, recoveryKey: p.recovery)
        #expect(restarted.handleDevice(request).issue == .forbidden)
        let other = try p.a.sign(.backup, epoch: p.epoch)
        #expect(restarted.handleDevice(.init(payload: other.payload, signature: request.signature)).issue == .forbidden)
        let impostor = DeviceIdentity(owner: p.lab.keys.owner, id: p.a.id)
        #expect(try p.call(.changes(since: 0), as: impostor).issue == .forbidden)
        let wrongOwner = DeviceIdentity(owner: UUID(), id: p.a.id)
        #expect(try p.call(.changes(since: 0), as: wrongOwner).issue == .forbidden)
        let bad = DeviceRequest(payload: Data(count: DeviceRequest.bodyLimit + 1), signature: Data(count: 64))
        #expect(restarted.handleDevice(bad).issue == .forbidden)
        #expect(throws: DomainError.forbidden) {
            try restarted.enroll(impostor.registration(grants: Grants(), expires: Date().addingTimeInterval(5)))
        }
    }

    @Test func grantExpiryRevocationClockAndEpoch() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        let now = Date()
        for delta in [-40.0, 40.0, 4000.0] {
            let time = now.addingTimeInterval(delta)
            let request = try p.a.sign(.changes(since: 0), epoch: p.epoch, issued: time)
            #expect(p.db.handleDevice(request, now: delta == 4000 ? time : now).issue == .forbidden)
        }
        #expect(try p.db.handleDevice(p.a.sign(.backup, epoch: nil)).issue == .epoch)
        #expect(try p.db.handleDevice(p.a.sign(.changes(since: 1), epoch: nil)).issue == .epoch)
        #expect(try p.db.handleDevice(p.a.sign(.changes(since: 0), epoch: UUID())).issue == .epoch)
        let pending = try p.b.sign(.changes(since: 0), epoch: p.epoch)
        try p.db.revoke(p.b.id)
        #expect(p.db.handleDevice(pending).issue == .forbidden)
        #expect(try p.call(.changes(since: 0)).snapshot != nil)
    }

    @Test func permissionsAreIntersectedAndRejectedCommandsConsumeNonces() throws {
        var policy = Grants()
        policy.blockedWrites = [.sport]
        let p = try Pair(grants: policy)
        defer { p.lab.clean() }
        let fact = try p.proof(.init(.remember, data: Draft("Синтетика")))
        let request = try p.b.sign(.commit(fact), epoch: p.epoch)
        #expect(p.db.handleDevice(request).issue == .forbidden)
        #expect(try p.db.handleDevice(p.b.sign(.changes(since: 0), epoch: p.epoch,
            nonce: Codec.decode(DeviceCommand.self, request.payload).nonce)).issue == .forbidden)
        #expect(try p.call(.commit(fact), grants: Grants(memory: false)).issue == .forbidden)
        #expect(try p.call(.backup, as: p.b).issue == .forbidden)
        #expect(try p.call(.previewBackup, as: p.b).issue == .forbidden)
        var draft = Draft("Проба")
        draft.category = .sport
        #expect(try p.call(.commit(p.proof(.init(.remember, data: draft)))).issue == .forbidden)
        draft.sensitivity = .device
        draft.category = .general
        #expect(try p.call(.commit(p.proof(.init(.remember, data: draft)))).issue == .forbidden)
        let expired = try p.proof(.init(.remember, data: Draft("Поздно")), now: Date().addingTimeInterval(-61))
        #expect(try p.call(.commit(expired)).issue == .expired)
        let task = try p.proof(.init(.createTask, data: Draft("Задача", kind: .task)))
        #expect(try p.call(.commit(task), as: p.b).committed == true)
        #expect(try p.call(.changes(since: 0)).snapshot?.records.count == 1)
    }

    @Test func deviceScopedReceiptSurvivesFreshNonceAndLostResponse() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        let task = Mutation(.createTask, data: Draft("Проверить дедлайн", kind: .task))
        let action = try p.proof(task)
        _ = try p.call(.commit(action))
        let lookup = try RemoteOperation.receipt(task.id, digest: RemoteOperation.digest(task))
        #expect(try p.call(lookup).committed == true)
        #expect(try p.call(lookup, as: p.b).issue == .conflict)
        #expect(try p.call(.receipt(task.id, digest: Data())).issue == .invalid)
        #expect(try p.call(.commit(action)).committed == true)
        #expect(try p.call(.commit(action), as: p.b).issue == .conflict)
        let replacement = Mutation(.createTask, data: Draft("Вторая", kind: .task), id: task.id)
        #expect(try p.call(.commit(p.proof(replacement))).issue == .conflict)
        #expect(try p.call(.changes(since: 0)).snapshot?.cursor == 1)
    }

    @Test func rateLimitIsScopedAndExpires() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        let now = Date()
        for i in 0..<241 {
            let request = try p.b.sign(.changes(since: 0), epoch: p.epoch, issued: now)
            let result = p.db.handleDevice(request, now: now)
            #expect(i == 240 ? result.issue == .throttled : result.snapshot != nil)
        }
        #expect(try p.call(.changes(since: 0)).snapshot != nil)
        let later = now.addingTimeInterval(12)
        #expect(try p.db.handleDevice(p.b.sign(.changes(since: 0), epoch: p.epoch, issued: later),
                                     now: later).snapshot != nil)
    }

    @Test func backupCanRecoverOnNewHostButCannotRestoreDeviceAccess() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        let op = Mutation(.remember, data: Draft("Перенос"))
        #expect(try p.call(.commit(p.proof(op))).committed == true)
        #expect(try p.call(.backup).committed == true)
        let service = ProfileKeys(owner: p.lab.keys.owner).service
        let fresh = Bootstrap(key: service)
        let target = p.lab.dir.appendingPathComponent("restore")
        let wrong = try Repository(directory: target, access: fresh, backupDirectory: p.lab.data)
        #expect(wrong.handle(Request(.restore, access: fresh)).issue == .damaged)
        let recovered = try Repository(directory: target, access: fresh, recoveryKey: p.recovery, backupDirectory: p.lab.data)
        let restored = recovered.handle(Request(.restore, access: fresh))
        let epoch = try #require(restored.epoch)
        #expect(epoch != p.epoch && restored.snapshot?.cursor == 1)
        let oldRequest = try p.a.sign(.changes(since: 0), epoch: p.epoch)
        #expect(recovered.handleDevice(oldRequest).issue == .forbidden)
        try recovered.enroll(p.a.registration(grants: Grants(), expires: Date().addingTimeInterval(300)))
        #expect(recovered.handleDevice(oldRequest).issue == .epoch)
        let lookup = try RemoteOperation.receipt(op.id, digest: RemoteOperation.digest(op))
        #expect(try recovered.handleDevice(p.a.sign(lookup, epoch: epoch)).committed == true)
        #expect(recovered.handle(Request(.restore, access: fresh)).issue == .forbidden)
    }

    @Test func encryptedIndexProtectsIncrementalReads() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        for item in ["Один", "Два"] {
            let approval = try p.proof(.init(.remember, data: Draft(item)))
            #expect(try p.call(.commit(approval)).committed == true)
        }
        var database: OpaquePointer?
        try #require(sqlite3_open(p.lab.data.appendingPathComponent("main.sqlite").path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, "UPDATE records SET cursor=1 WHERE cursor=2", nil, nil, nil) == SQLITE_OK)
        #expect(try p.call(.changes(since: 1)).issue == .damaged)
        #expect(try p.call(.changes(since: 0)).issue == .damaged)
    }

    @Test func labFilesRefusePublicPermissionsLinksAndOverwrite() throws {
        let lab = Lab()
        defer { lab.clean() }
        let file = lab.dir.appendingPathComponent("sample.secret")
        try LabFiles.create(lab.keys, at: file)
        #expect(throws: DomainError.storage) { try LabFiles.create(ProfileKeys(), at: file) }
        let alias = lab.dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        #expect(throws: DomainError.storage) { try LabFiles.read(ProfileKeys.self, at: alias) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(throws: DomainError.storage) { try LabFiles.read(ProfileKeys.self, at: file) }
    }

    @Test func serverPolicyAndRotationCannotBeBypassedByDevice() throws {
        let p = try Pair()
        defer { p.lab.clean() }
        let restricted = Bootstrap(key: p.lab.keys.service, grants: Grants(memory: false))
        let limited = try Repository(directory: p.lab.data, access: restricted, recoveryKey: p.recovery)
        let fact = try p.proof(.init(.remember, data: Draft("Синтетика")))
        #expect(try limited.handleDevice(p.a.sign(.commit(fact), epoch: p.epoch)).issue == .forbidden)
        let replacement = DeviceIdentity(owner: p.lab.keys.owner)
        let until = Date().addingTimeInterval(600)
        #expect(throws: DomainError.forbidden) {
            try p.db.replace(p.b.id, with: replacement.registration(grants: Grants(), maintenance: true, expires: until))
        }
        #expect(try p.call(.changes(since: 0), as: p.b).snapshot != nil)
        try p.db.replace(p.b.id, with: replacement.registration(grants: Grants(memory: false), expires: until))
        #expect(try p.call(.changes(since: 0), as: p.b).issue == .forbidden)
        #expect(try p.call(.changes(since: 0), as: replacement).snapshot != nil)
        #expect(try p.call(.commit(fact), as: replacement).issue == .forbidden)
    }

    @Test func damagedLatestDoesNotOverwriteGoodPreviousGeneration() throws {
        let lab = Lab()
        defer { lab.clean() }
        let dir = lab.dir.appendingPathComponent("backups")
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access, backupDirectory: dir)
        func write(_ text: String) throws {
            let item = try lab.sign(.init(.remember, data: Draft(text)))
            try #require(db.handle(Request(.commit(item), access: access)).committed == true)
            try #require(db.handle(Request(.backup, access: access)).committed == true)
        }
        try write("Резерв 1")
        try write("Резерв 2")
        let base = lab.keys.owner.uuidString
        let prior = dir.appendingPathComponent(base + ".previous.mainbackup")
        let current = dir.appendingPathComponent(base + ".mainbackup")
        let before = try Data(contentsOf: prior)
        try ProtectedFiles.write(Data(count: 12), to: current)
        #expect(db.handle(Request(.previewBackup, access: access)).issue == .damaged)
        try write("Резерв 3")
        #expect(try Data(contentsOf: prior) == before)
        #expect(db.handle(Request(.previewBackup, access: access)).snapshot?.cursor == 3)
    }

    @Test func oversizedLatestCanBeRepairedOnlyWithVerifiedLiveHistory() throws {
        let lab = Lab()
        defer { lab.clean() }
        let dir = lab.dir.appendingPathComponent("backups")
        let access = lab.access
        let db = try Repository(directory: lab.data, access: access, backupDirectory: dir)
        func call(_ route: Request.Route) -> Response { db.handle(Request(route, access: access)) }
        let first = Mutation(.remember, data: Draft("Синтетическая запись для удаления"))
        try #require(try call(.commit(lab.sign(first))).committed == true)
        try #require(call(.backup).committed == true)
        let second = Mutation(.remember, data: Draft("Сохранённая запись"))
        try #require(try call(.commit(lab.sign(second))).committed == true)
        try #require(call(.backup).committed == true)
        let base = lab.keys.owner.uuidString
        let prior = dir.appendingPathComponent(base + ".previous.mainbackup")
        let current = dir.appendingPathComponent(base + ".mainbackup")
        let previousBytes = try Data(contentsOf: prior)
        let state = try #require(call(.changes(since: 0)).snapshot)
        let original = try #require(state.record(first.target))
        let deletion = try lab.sign(.init(.forget, existing: original), state: state)
        try #require(call(.commit(deletion)).committed == true)

        // A sparse file exercises the actual size limit without allocating 64 MiB.
        let oversized: UInt64 = 64 * 1024 * 1024 + 1
        let file = try FileHandle(forWritingTo: current)
        try file.truncate(atOffset: oversized)
        try file.close()
        #expect(call(.previewBackup).issue == .damaged)
        let witness = lab.dir.appendingPathComponent("deletions/" + base + ".sealed")
        let saved = lab.dir.appendingPathComponent("saved-deletion-journal")
        try FileManager.default.moveItem(at: witness, to: saved)
        #expect(call(.backup).issue == .damaged)
        #expect((try FileManager.default.attributesOfItem(atPath: current.path)[.size] as? NSNumber)?.uint64Value == oversized)
        #expect(try Data(contentsOf: prior) == previousBytes)
        try FileManager.default.moveItem(at: saved, to: witness)

        // With the authentic witness restored, replace only the damaged newest copy.
        try #require(call(.backup).committed == true)
        #expect(try Data(contentsOf: prior) == previousBytes)
        let reopened = try Repository(directory: lab.dir.appendingPathComponent("restored"),
                                      access: access, backupDirectory: dir)
        let restored = try #require(reopened.handle(Request(.restore, access: access)).snapshot)
        #expect(restored.cursor == 3)
        #expect(restored.record(first.target)?.deleted == true)
        #expect(restored.record(second.target)?.current?.text == "Сохранённая запись")
    }

    @MainActor @Test func privateWindowRemainsLocalWithExplicitPlanningConflict() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let a = try lab.workspace(lab.server())
        let b = try lab.workspace(lab.server(), client: "second")
        await a.sync()
        await b.sync()
        let date = Schedule.day(Date(), plus: 1).addingTimeInterval(12 * 3600)
        var hidden = Draft("Закрытая встреча", kind: .task)
        hidden.sensitivity = .device
        hidden.booking = Booking(30, start: date, type: .fixed)
        let privateAction = try a.propose(.init(.createTask, data: hidden))
        try await a.confirm(privateAction)
        var shared = Draft("Семинар", kind: .task)
        shared.booking = Booking(45, start: date, type: .fixed)
        try await b.confirm(b.propose(.init(.createTask, data: shared)))
        await a.sync()
        let plan = Planner.plan(a.records, date: date)
        #expect(plan.items.count == 2 && plan.notices.contains { $0.contains("конфликт времени") })
        #expect(b.record(privateAction.operation.target) == nil && b.cursor == 1)
        await a.offline()
        await b.offline()
    }
}
