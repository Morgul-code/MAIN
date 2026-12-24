import Foundation
import MainDomain
import MainStore
import Testing
@testable import MainCore

struct AuditRecoveryTests {
    @Test func olderBackupCannotReactivateModelAccess() throws {
        let lab = Lab()
        defer { lab.clean() }
        let access = lab.access, audience = String(repeating: "d", count: 64)
        let db = try Repository(directory: lab.data, access: access)
        var item = Draft("Парус старая запись")
        item.audience = audience
        var state = Snapshot(owner: lab.keys.owner)
        func persist(_ op: Mutation) throws {
            let proof = try lab.sign(op, state: state)
            #expect(db.handle(Request(.commit(proof), access: access)).committed == true)
            state = try #require(db.handle(Request(.changes(since: 0), access: access)).snapshot)
        }
        try persist(.init(.remember, data: item))
        item.text = "Парус другая версия"
        try persist(.init(.revise, data: item, existing: state.records.first))
        let removed = try #require(state.records.first)
        item.text = "Парус без разрешения"
        let keep = Mutation(.remember, data: item)
        try persist(keep)
        item.text += " исправлено"
        try persist(.init(.revise, data: item, existing: state.record(keep.target)))
        #expect(db.handle(Request(.backup, access: access)).committed == true)
        try persist(.init(.forget, existing: removed))
        #expect(state.record(removed.id)?.deleted == true)
        let preview = db.handle(Request(.previewBackup, access: access))
        #expect(preview.snapshot?.record(removed.id)?.deleted == true)
        let dest = lab.dir.appendingPathComponent("restore")
        try ProtectedFiles.prepare(dest)
        for file in try FileManager.default.contentsOfDirectory(at: lab.data, includingPropertiesForKeys: nil)
            where file.pathExtension == "mainbackup" {
            try FileManager.default.copyItem(at: file, to: dest.appendingPathComponent(file.lastPathComponent))
        }
        let recovered = try Repository(directory: dest, access: access)
        let response = recovered.handle(Request(.restore, access: access))
        let reread = recovered.handle(Request(.changes(since: 0), access: access))
        for copy in [response, reread] {
            let rows = try #require(copy.snapshot?.records)
            #expect(copy.snapshot?.record(removed.id)?.deleted == true)
            let row = try #require(copy.snapshot?.record(keep.target))
            #expect(row.revision == 2 && row.history.count == 2 && row.current?.text == item.text)
            #expect(row.history.allSatisfy { $0.data.audience == nil && !$0.data.localContext })
            #expect(PersonalContext.retrieve("Парус", records: rows, mode: .cloud, audience: audience) == .empty)
            #expect(PersonalContext.retrieve("Парус", records: rows, mode: .local) == .empty)
        }
    }
}
