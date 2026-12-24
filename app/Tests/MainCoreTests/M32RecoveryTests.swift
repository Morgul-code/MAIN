import Foundation
import MainDomain
import MainStore
import Testing
@testable import MainCore

private final class RecoveryFixture {
    let lab: Lab
    let db: Repository
    let access: Bootstrap
    var state: Snapshot
    var owner: String { lab.keys.owner.uuidString }
    var journal: URL { lab.dir.appendingPathComponent("deletions/" + owner + ".sealed") }
    var witness: URL { lab.dir.appendingPathComponent("witness/" + owner) }
    var archive: URL { lab.data.appendingPathComponent(owner + ".mainbackup") }

    init() throws {
        let lab = Lab()
        self.lab = lab
        access = lab.access
        state = Snapshot(owner: lab.keys.owner)
        db = try Repository(directory: lab.data, access: access)
    }

    @discardableResult func apply(_ op: Mutation) throws -> Record {
        let proof = try lab.sign(op, state: state)
        try #require(db.handle(Request(.commit(proof), access: access)).committed == true)
        state = try #require(db.handle(Request(.changes(since: 0), access: access)).snapshot)
        return try #require(state.record(op.target))
    }

    func backup() throws {
        try #require(db.handle(Request(.backup, access: access)).committed == true)
    }

    func target(in root: URL? = nil, authority: URL? = nil) throws -> Repository {
        let dir = (root ?? lab.dir).appendingPathComponent(UUID().uuidString)
        return try Repository(directory: dir, access: access, backupDirectory: lab.data, authorityRoot: authority)
    }

    func restore() throws -> Response { try target().handle(Request(.restore, access: access)) }
    func preview() -> Response { db.handle(Request(.previewBackup, access: access)) }
}

struct M32RecoveryTests {
    @Test func cascadeSurvivesOlderArchiveAndAfterSnapshotIdentifiersStayBlocked() throws {
        let f = try RecoveryFixture()
        defer { f.lab.clean() }
        let source = try f.apply(.init(.remember, data: Draft.entry(.course, title: "Теория узлов")))
        let child = try f.apply(.init(.createTask, data: Modules.preparation(source, minutes: 25, records: f.state.records)))
        var summary = Draft("Конспект узлов", kind: .summary)
        summary.derivedFrom = [child.id]
        let note = try f.apply(.init(.remember, data: summary))
        try f.backup()
        let newer = try f.apply(.init(.remember, data: Draft("Новая запись")))
        try f.apply(.init(.forget, existing: newer))
        try f.apply(.init(.forget, existing: source))
        let db = try f.target()
        let restored = db.handle(Request(.restore, access: f.access))
        let reread = db.handle(Request(.changes(since: 0), access: f.access))
        for response in [f.preview(), restored, reread] {
            let state = try #require(response.snapshot)
            for id in [source.id, child.id, note.id] { #expect(state.record(id)?.deleted == true) }
            #expect(state.record(newer.id) == nil)
        }
        let replay = Mutation(.remember, data: Draft("Повтор"), target: newer.id)
        let proof = try f.lab.sign(replay, state: restored.snapshot)
        #expect(db.handle(Request(.commit(proof), access: f.access)).issue == .forbidden)
        #expect(db.handle(Request(.backup, access: f.access)).committed == true)
        #expect(try f.restore().snapshot?.records.allSatisfy(\.deleted) == true)
    }

    @Test func revisionErasesDerivedDataBeforeFirstPostEditBackup() throws {
        let f = try RecoveryFixture()
        defer { f.lab.clean() }
        let source = try f.apply(.init(.remember, data: Draft("Версия первая")))
        var summary = Draft("Старое резюме", kind: .summary)
        summary.derivedFrom = [source.id]
        let dependent = try f.apply(.init(.remember, data: summary))
        try f.backup()
        try f.apply(.init(.revise, data: Draft("Версия исправлена"), existing: source))
        let restored = try #require(try f.restore().snapshot)
        #expect(restored.record(dependent.id)?.deleted == true)
        #expect(restored.record(source.id)?.current?.localContext == false)
        #expect(f.preview().snapshot?.record(source.id)?.current == nil)
    }

    @Test func replayMissingOrCorruptEvidenceBlocksRecoveryAndWrites() throws {
        let f = try RecoveryFixture()
        defer { f.lab.clean() }
        let item = try f.apply(.init(.remember, data: Draft("Удаляемая запись")))
        try f.backup()
        let old = try Data(contentsOf: f.journal)
        try f.apply(.init(.forget, existing: item))
        let fresh = try Data(contentsOf: f.journal)
        let marker = f.witness.appendingPathComponent("2.sealed")
        let current = try Data(contentsOf: marker)
        let db = try f.target()
        func rejected() throws {
            let response = db.handle(Request(.restore, access: f.access))
            #expect(response.issue == .damaged && response.snapshot == nil)
            #expect(f.preview().issue == .damaged)
            #expect(f.db.handle(Request(.backup, access: f.access)).issue == .damaged)
            let proof = try f.lab.sign(.init(.remember, data: Draft("Не записывать")))
            #expect(f.db.handle(Request(.commit(proof), access: f.access)).issue == .damaged)
        }
        try ProtectedFiles.write(old, to: f.journal)
        try rejected()
        try ProtectedFiles.write(fresh, to: f.journal)
        try ProtectedFiles.write(Data(count: 12), to: marker)
        try rejected()
        try FileManager.default.moveItem(at: marker, to: f.lab.dir.appendingPathComponent("saved-marker"))
        try rejected()
        try ProtectedFiles.write(current, to: marker)
        try FileManager.default.moveItem(at: f.journal, to: f.lab.dir.appendingPathComponent("saved-journal"))
        try rejected()
        try ProtectedFiles.write(fresh, to: f.journal)
        let restored = db.handle(Request(.restore, access: f.access))
        #expect(restored.snapshot?.record(item.id)?.deleted == true)
    }

    @Test func coldRestoreRequiresOriginalWitnessEvenWithMatchingFiles() throws {
        let f = try RecoveryFixture()
        defer { f.lab.clean() }
        let item = try f.apply(.init(.remember, data: Draft("Удалить после снимка")))
        try f.backup()
        let other = f.lab.dir.appendingPathComponent("other")
        try ProtectedFiles.prepare(other)
        for folder in ["deletions", "witness"] {
            try FileManager.default.copyItem(at: f.lab.dir.appendingPathComponent(folder),
                                            to: other.appendingPathComponent(folder))
        }
        try f.apply(.init(.forget, existing: item))
        let lost = f.lab.dir.appendingPathComponent("lost")
        let blank = try f.target(in: lost)
        let saved = try Data(contentsOf: f.archive)
        #expect(blank.handle(Request(.restore, access: f.access)).issue == .damaged)
        #expect(blank.handle(Request(.backup, access: f.access)).issue == .damaged)
        #expect(try Data(contentsOf: f.archive) == saved)
        #expect(try f.target(in: other).handle(Request(.restore, access: f.access)).issue == .damaged)
        let verified = try f.target(in: other, authority: f.lab.dir)
        #expect(verified.handle(Request(.restore, access: f.access)).snapshot?.record(item.id)?.deleted == true)
    }

    @Test func serverDirectoryLossAndSubsequentWriteCannotReopenStaleDatabase() throws {
        let f = try RecoveryFixture()
        defer { f.lab.clean() }
        let item = try f.apply(.init(.remember, data: Draft("Синтетический первоисточник")))
        let survivor = try f.apply(.init(.remember, data: Draft("Независимая запись")))
        try f.backup()
        let previous = try f.target()
        try #require(previous.handle(Request(.restore, access: f.access)).snapshot?.records.count == 2)
        try f.apply(.init(.forget, existing: item))
        // A restored sibling can no longer read any copy that predates a new deletion.
        #expect(previous.handle(Request(.changes(since: 0), access: f.access)).issue == .damaged)
        #expect(previous.handle(Request(.backup, access: f.access)).issue == .damaged)
        let bytes = try Data(contentsOf: f.archive)
        let source = f.lab.data
        try FileManager.default.moveItem(at: source, to: f.lab.dir.appendingPathComponent("quarantined"))
        try ProtectedFiles.write(bytes, to: f.archive)
        #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent("main.sqlite").path))
        let replacement = try Repository(directory: source, access: f.access)
        let reply = replacement.handle(Request(.restore, access: f.access))
        let state = try #require(reply.snapshot)
        #expect(state.record(item.id)?.deleted == true)
        #expect(state.record(survivor.id)?.current?.text == "Независимая запись")
        let command = try f.lab.sign(.init(.forget, existing: state.record(survivor.id)), state: state)
        #expect(replacement.handle(Request(.commit(command), access: f.access)).committed == true)
        #expect(try f.restore().snapshot?.records.allSatisfy(\.deleted) == true)
    }

    @Test func legacyFullRestoreDoesNotInventEmptyDeletionHistory() throws {
        struct Legacy: Codable {
            let snapshot: Snapshot
            let receipts: [[String]]
            let format: Int
            let created: Date
        }
        let f = try RecoveryFixture()
        defer { f.lab.clean() }
        let op = Mutation(.remember, data: Draft("Старая копия"))
        let item = try f.apply(op)
        let tag = try f.access.key.fingerprint(op).base64EncodedString()
        let legacy = Legacy(snapshot: f.state, receipts: [[op.id.uuidString, tag]], format: 2, created: Date())
        try ProtectedFiles.write(f.access.key.cipher.seal(legacy, context: f.owner + "/backup.v2"), to: f.archive)
        #expect(f.preview().snapshot?.record(item.id)?.current != nil)
        try f.apply(.init(.forget, existing: item))
        #expect(f.preview().snapshot?.record(item.id)?.deleted == true)
        #expect(try f.restore().issue == .damaged)
        try f.backup()
        #expect(try f.restore().snapshot?.record(item.id)?.deleted == true)
    }
}
