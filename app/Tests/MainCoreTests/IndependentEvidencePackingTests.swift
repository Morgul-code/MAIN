import MainDomain
import Testing
@testable import MainCore

@MainActor struct IndependentEvidencePackingTests {
    private func hits(_ count: Int) throws -> [MemoryRanker.Hit] {
        let drafts = (0..<count).map { Draft("Синтетическое свидетельство \($0)") }
        let rows = try Examples().snapshot(drafts).records
        return try rows.map { row in
            let draft = try #require(row.current)
            return MemoryRanker.Hit(record: row, data: draft, score: 1, matched: [])
        }
    }

    private func group(_ required: [MemoryRanker.Hit], _ optional: [MemoryRanker.Hit] = []) -> MemoryRanker.EvidenceGroup {
        .init(required: required, optional: optional)
    }

    @Test func allClausesFitBeforeOptionalEvidence() throws {
        let h = try hits(7)
        let result = MemoryRanker.pack([
            group([h[0], h[1]]), group([h[2]], [h[4], h[5]]), group([h[3]], [h[6]])
        ])
        #expect(result.map(\.record.id) == h[0...3].map(\.record.id))
    }

    @Test func overBudgetPrefersMoreCompleteAnswersOverPartialAlias() throws {
        let h = try hits(5)
        let result = MemoryRanker.pack([
            group([h[0], h[1]]), group([h[2], h[3]]), group([h[4]])
        ])
        #expect(result.map(\.record.id) == [h[0], h[1], h[4]].map(\.record.id))
        #expect(!result.contains { $0.record.id == h[2].record.id || $0.record.id == h[3].record.id })
    }

    @Test func sharedNameBindingOnlyCostsOneSlot() throws {
        let h = try hits(5)
        let result = MemoryRanker.pack([
            group([h[0], h[1]]), group([h[0], h[2]]), group([h[3]], [h[4]])
        ])
        #expect(result.map(\.record.id) == h[0...3].map(\.record.id))
    }

    @Test func rankRetrievesAllThreeIndependentClauses() throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Кларнет лежит в футляре"),
            Draft("Скрипка находится на полке"),
            Draft("Рожок в шкафу"),
            Draft("Ноутбук заряжается")
        ]).records
        let question = "Где кларнет и где скрипка и где рожок?"
        let clauses = MemoryRanker.clauses(question)
        #expect(clauses.count == 3)
        let result = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(result.clarification == nil)
        #expect(Set(result.ids) == Set(rows.prefix(3).map(\.id)))
    }

    @Test func optionalDedupAndSingleClauseOrdering() throws {
        let h = try hits(5)
        let result = MemoryRanker.pack([group([h[0]], [h[1], h[0], h[2], h[3], h[4]])])
        #expect(result.map(\.record.id) == h[0...3].map(\.record.id))
        #expect(MemoryRanker.pack([group([h[0], h[1]])], limit: 1).isEmpty)
        #expect(MemoryRanker.pack([]).isEmpty)
    }

    @Test func threeDirectAnswersTakePriorityWhenAliasWouldExhaustBudget() throws {
        let h = try hits(6)
        let result = MemoryRanker.pack([
            group([h[0], h[1]]), group([h[2]]), group([h[3]]), group([h[4]], [h[5]])
        ])
        #expect(result.map(\.record.id) == h[2...5].map(\.record.id))
    }
}
