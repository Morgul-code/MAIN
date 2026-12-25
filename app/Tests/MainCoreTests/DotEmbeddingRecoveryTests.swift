import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotEmbeddingRecoveryTests {
    private func tag(_ http: StubHTTP) throws {
        try http.enqueue(["models": [["name": MemorySearch.tag, "digest": MemorySearch.digest]]])
    }
    private func vectors(_ http: StubHTTP, _ axes: [Int]) throws {
        let data = axes.map { a in (0..<MemorySearch.dimension).map { $0 == a ? 1 : 0 } }
        try http.enqueue(["model": MemorySearch.tag, "embeddings": data])
    }
    private func tooLong(_ http: StubHTTP) throws {
        try http.enqueue(["error": "the input length exceeds the context length"], status: 400)
    }

    @Test func oversizedDocumentDoesNotDisableOtherDocumentsOrLexicalEvidence() async throws {
        let http = StubHTTP(), search = MemorySearch(http: http), f = Examples()
        var rows = try f.snapshot([Draft("Скетч для журнала"), Draft("Эскиз сцены хранится в папке"),
                                   Draft("Урок игры на флейте")]).records
        try tag(http)
        try tooLong(http) // entire batch rejected
        try vectors(http, [1])
        try tooLong(http) // identify one oversized input
        try vectors(http, [2])
        try vectors(http, [1])
        let first = await search.context("Какая иллюстрация нужна?", records: rows, mode: .local)
        #expect(first?.ids == [rows[0].id] && search.indexed == 2 && search.usedVectors)
        #expect(first?.searchCoverage == .partial)
        #expect(http.sent.count == 6)

        try tag(http)
        try vectors(http, [3])
        let second = await search.context("Где найти эскиз?", records: rows, mode: .local)
        #expect(second?.ids == [rows[1].id] && search.indexed == 2 && search.usedVectors)
        #expect(second?.searchCoverage == .partial)
        #expect(http.sent.count == 8) // rejected input wasn't resent

        // Same ID/revision, changed contents, even after rollback: re-index.
        rows[1].history = try f.snapshot([Draft("Эскиз сцены хранится в архиве")]).records[0].history
        try tag(http)
        try vectors(http, [3])
        try vectors(http, [3])
        let revised = await search.context("Где найти эскиз?", records: rows, mode: .local)
        #expect(revised?.payload.contains("архиве") == true && search.indexed == 3 && search.usedVectors)
        #expect(revised?.searchCoverage == .hybrid)
        #expect(first?.searchCoverage == .partial) // snapshot, not mutable global state
        #expect(http.sent.count == 11)
    }

    @Test func revocationInterruptsIsolationBeforeAnotherInput() async throws {
        let http = StubHTTP(), search = MemorySearch(http: http)
        let rows = try Examples().snapshot([Draft("Первый документ"), Draft("Второй документ")]).records
        try tag(http)
        try tooLong(http)
        try vectors(http, [0])
        let result = await search.context("Документ", records: rows, mode: .local) { http.sent.count < 3 }
        #expect(result == nil && search.indexed == 0 && !search.usedVectors && http.sent.count == 3)
    }

    @Test func unknownBadRequestIsNotRetriedAndInvalidatesVectors() async throws {
        let http = StubHTTP(), search = MemorySearch(http: http)
        let rows = try Examples().snapshot([Draft("Курс оптики"), Draft("Встреча редакции")]).records
        try tag(http)
        try http.enqueue(["error": "invalid model request"], status: 400)
        let result = await search.context("Курс оптики", records: rows, mode: .local)
        #expect(result?.ids == [rows[0].id] && search.indexed == 0 && !search.usedVectors)
        #expect(result?.searchCoverage == .lexical)
        #expect(http.sent.count == 2)
    }

    @Test func queryOverflowKeepsValidatedCacheForNextRequest() async throws {
        let http = StubHTTP(), search = MemorySearch(http: http)
        let rows = try Examples().snapshot([Draft("Семинар по физике во вторник")]).records
        try tag(http)
        try vectors(http, [1])
        try tooLong(http)
        let first = await search.context("Когда семинар?", records: rows, mode: .local)
        #expect(first?.ids == [rows[0].id] && search.indexed == 1 && !search.usedVectors)
        #expect(first?.searchCoverage == .lexical)
        try tag(http)
        try vectors(http, [1])
        let next = await search.context("Когда семинар?", records: rows, mode: .local)
        #expect(next?.ids == [rows[0].id] && search.indexed == 1 && search.usedVectors && http.sent.count == 5)
        #expect(next?.searchCoverage == .hybrid && first?.searchCoverage == .lexical)
    }

    // Explicit isolated local runtime only. Never starts a provider or
    // downloads models in a normal test run.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIN_DOT_LIVE_OVERFLOW"] == "1"))
    func realPinnedModelRetainsValidVectorWithOversizedUnicodeRecord() async throws {
        let search = MemorySearch()
        let rows = try Examples().snapshot([
            Draft("Семинар по физике во вторник"),
            Draft("Эскиз сцены хранится в папке. " + String(repeating: "🧑‍🚀", count: 800))
        ]).records
        let first = await search.context("Когда семинар?", records: rows, mode: .local)
        #expect(first?.ids == [rows[0].id] && search.indexed == 1 && search.usedVectors)
        let second = await search.context("Где найти эскиз?", records: rows, mode: .local)
        // The long document is found lexically but cannot be forwarded as
        // a clipped generator assertion; return its authorized local card.
        #expect(second?.ids.isEmpty == true && second?.payload.isEmpty == true && second?.clarification != nil)
        #expect(second?.sources.map(\.id) == [rows[1].id] && search.indexed == 1 && search.usedVectors)
        #expect(first?.searchCoverage == .partial && second?.searchCoverage == .partial)
    }

    @Test func isolationHasFixedBudgetAndNoPhantomVectors() async throws {
        let http = StubHTTP(), search = MemorySearch(http: http)
        let rows = try Examples().snapshot((0..<12).map { Draft("Запись проекта \($0)") }).records
        try tag(http)
        for _ in 0..<2 {
            try tooLong(http)
            for _ in 0..<MemorySearch.documentBatchSize { try tooLong(http) }
        }
        try tooLong(http)
        _ = await search.context("Проекты", records: rows, mode: .local)
        #expect(search.indexed == 0 && !search.usedVectors && http.sent.count == 12)
        try tag(http)
        try vectors(http, [1,2,3,4])
        try vectors(http, [1])
        _ = await search.context("Проекты", records: rows, mode: .local)
        #expect(search.indexed == 4 && search.usedVectors && http.sent.count == 15)
    }
    @Test func coverageDoesNotLeakIntoPayloadOrUnrelatedExchange() async throws {
        let http = StubHTTP(), search = MemorySearch(http: http), f = Examples()
        let rows = try f.snapshot([Draft("Семинар по физике во вторник")]).records
        let question = "Когда семинар?"
        let direct = PersonalContext.retrieve(question, records: rows, mode: .local)
        let lexical = await search.context(question, records: rows, mode: .local, useVectors: false)
        #expect(lexical?.searchCoverage == .lexical)
        #expect(lexical?.payload == direct.payload && lexical?.ids == direct.ids)
        #expect(http.sent.isEmpty)
        let unrelated = await search.context("Что такое квазары?", records: rows, mode: .local, useVectors: false)
        #expect(unrelated == .empty)
        #expect(unrelated?.searchCoverage == nil && lexical?.searchCoverage == .lexical)
        search.invalidate([])
        let absent = await search.context(question, records: [], mode: .local)
        #expect(absent == .empty && absent?.searchCoverage == nil)
        #expect(search.indexed == 0 && !search.usedVectors)
    }
}
