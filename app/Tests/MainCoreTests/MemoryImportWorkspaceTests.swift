import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct MemoryImportWorkspaceTests {
    @Test func selectedRowsAreAtomicLocalAndPersistent() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let preview = try MemoryImport.curated("Я учусь на инженерном факультете\nЯ предпочитаю короткие отчёты")
        #expect(ws.records.isEmpty)
        #expect(throws: DomainError.forbidden) {
            _ = try ws.importMemory(preview.candidates, confidential: true)
        }
        #expect(ws.records.isEmpty && ws.queue.isEmpty)
        let imported = try ws.importMemory(preview.candidates, confidential: false)
        #expect(imported.saved == 2 && imported.duplicates == 0)
        #expect(ws.records.allSatisfy { $0.current?.sensitivity == .device && $0.current?.audience == nil })
        #expect(ws.queue.isEmpty && ws.cursor == 0 && ws.approval == nil)
        #expect(try ws.importMemory(preview.candidates, confidential: false).duplicates == 2)
        #expect(PersonalContext.retrieve("короткие отчёты", records: ws.records, mode: .gemini).ids.isEmpty)
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.records.count == 2)
        #expect(reopened.records == ws.records)
    }

    @Test func blockedCategoryRollsBackWholeSelection() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        var grants = ws.grants
        grants.blockedWrites.insert(.values)
        try ws.allow(grants)
        let preview = try MemoryImport.curated("Я учусь на инженерном факультете\nЯ предпочитаю короткие отчёты")
        #expect(preview.candidates.count == 2)
        #expect(throws: DomainError.forbidden) { try ws.importMemory(preview.candidates, confidential: false) }
        #expect(ws.records.isEmpty && ws.queue.isEmpty)
    }
}
