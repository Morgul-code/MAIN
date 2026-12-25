import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotPendingEvidenceTests {
    @Test func approvalSuspendsMemorySearchUntilResolved() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try await ws.confirm(ws.propose(.init(.remember, data: Draft("Синтетическое занятие по физике"))))
        let row = try #require(ws.records.first)
        let q = "Когда занятие по физике?"
        let pending = try ws.propose(.init(.forget, existing: row))
        #expect(ws.approval == pending)
        #expect(!ws.hasIndexableEvidence(q, mode: .local, audience: nil))
        #expect(await ws.evidence(q, mode: .local, audience: nil, session: nil, useVectors: false, isCurrent: { true }) == nil)
        #expect(ws.exactMemory(Intent.reference(row), mode: .local, audience: nil, session: nil).sources.isEmpty)
        try ws.cancel()
        #expect(ws.hasIndexableEvidence(q, mode: .local, audience: nil))
        #expect(await ws.evidence(q, mode: .local, audience: nil, session: nil, useVectors: false, isCurrent: { true }) != nil)
        await ws.offline()
    }
}
