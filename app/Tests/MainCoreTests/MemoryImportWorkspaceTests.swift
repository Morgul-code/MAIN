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
    @Test func correctionReviewCannotSilentlyOverwriteExistingMemory() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let oldFact = "Для проекта «Бюджет» я выбрал Java"
        let existing = try MemoryImport.curated(oldFact)
        _ = try ws.importMemory(existing.candidates, confidential: false)
        let savedOld = try #require(ws.records.first)
        let earlier: [String: Any] = ["id":"00000000000000000001", "quote":oldFact, "fact":oldFact, "observed":1_790_000_001.0]
        let recent: [String: Any] = ["id":"00000000000000000002", "quote":"Для проекта «Бюджет» бэкенд теперь на Go вместо Java", "fact":"Для проекта «Бюджет» бэкенд теперь на Go", "observed":1_790_000_002.0, "review":"correction", "history":[earlier]]
        let data = try JSONSerialization.data(withJSONObject: ["format":"main-memory-analysis-v2", "candidates":[recent]])
        let preview = try MemoryImport.file(data)
        #expect(preview.candidates.count == 1 && preview.candidates.first?.requiresIndividualReview == true)
        #expect(ws.records == [savedOld])
        let result = try ws.importMemory(preview.candidates, confidential: false)
        #expect(result.saved == 1 && ws.records.count == 2)
        #expect(ws.records.contains(savedOld))
        #expect(ws.records.contains(where: { $0.current?.text.contains("Go") == true && $0.current?.source.contains("00000000000000000001") == true }))
        #expect(ws.queue.isEmpty)
    }

}
