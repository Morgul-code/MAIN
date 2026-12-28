import Foundation
import MainDomain
import Testing
@testable import MainCore

struct MemoryImportTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func archive(_ text: String, stale: String = "Я люблю старые карты",
                         assistant: String = "Я люблю придуманные факты") throws -> Data {
        func node(_ parent: Any, _ role: String, _ text: String, _ stamp: Double) -> [String: Any] {
            ["parent": parent, "message": ["author": ["role": role], "create_time": stamp,
                                           "content": ["content_type": "text", "parts": [text]]]]
        }
        let mapping: [String: [String: Any]] = [
            "root": ["parent": NSNull(), "message": NSNull()],
            "old": node("root", "user", stale, 1_780_000_000),
            "actual": node("root", "user", text, 1_790_000_000),
            "answer": node("actual", "assistant", assistant, 1_790_000_001)
        ]
        return try JSONSerialization.data(withJSONObject: [
            ["title": "Synthetic", "current_node": "answer", "mapping": mapping]
        ])
    }

    @Test func activeBranchOnlyAndObservedDate() throws {
        let p = try MemoryImport.conversations(archive("Я учусь на 2 курсе"), now: now)
        #expect(p.examined == 1)
        let c = try #require(p.candidates.first)
        #expect(p.candidates.count == 1 && c.text == "Я учусь на 2 курсе")
        #expect(c.observed == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(c.conversation == "Synthetic" && c.category == .education)
        #expect(c.draft.sensitivity == .device && c.draft.audience == nil && c.draft.confidence == .reported)
    }

    @Test(arguments: ["Я предпочитаю короткие ответы", "I prefer short reports", "Я работаю над учебным проектом", "Я живу в небольшом городе"])
    func historyRecognizesLiteralStatements(_ text: String) throws {
        let p = try MemoryImport.conversations(archive(text), now: now)
        #expect(p.candidates.first?.text == text)
    }

    @Test(arguments: ["Создай задачу купить макет", "Я предпочитаю пароль abcdef", "Я люблю https://example.invalid", "Я думаю что люблю тесты", "Я хочу освоить язык?"])
    func historyRejectsUnsafeOrUncertain(_ text: String) throws {
        let p = try MemoryImport.conversations(archive(text), now: now)
        #expect(p.candidates.isEmpty && p.skipped == 1)
    }

    @Test func curatedExactRecordsDeduplicateAndDoNotExecute() throws {
        let p = try MemoryImport.curated("""
        - Предпочитает короткие отчёты
        2. Предпочитает короткие отчёты
        • Изучает алгоритмы в учебном проекте
        - Создай задачу написать отчёт
        - API key: example-key
        """, now: now)
        #expect(p.examined == 5 && p.skipped == 2 && p.duplicates == 1)
        #expect(Set(p.candidates.map(\.text)) == ["Предпочитает короткие отчёты", "Изучает алгоритмы в учебном проекте"])
        #expect(p.candidates.allSatisfy { !$0.draft.isTask && $0.draft.localContext && $0.draft.audience == nil })
    }

    @Test func malformedAndCyclicDoNotImport() throws {
        #expect(throws: (any Error).self) { try MemoryImport.conversations(Data("bad".utf8), now: now) }
        let cyclic = try JSONSerialization.data(withJSONObject: [["current_node": "a", "mapping": ["a": ["parent": "b"], "b": ["parent": "a"]]]])
        let p = try MemoryImport.conversations(cyclic, now: now)
        #expect(p.candidates.isEmpty && p.skipped == 1)
    }

    @Test func boundPreviewAndDistinctRows() throws {
        let data = (0..<220).map { "Учебный проект номер \($0)" }.joined(separator: "\n")
        let p = try MemoryImport.curated(data, now: now)
        #expect(p.candidates.count == 200 && p.beyondLimit == 20)
        #expect(Set(p.candidates.map(\.id)).count == 200)
    }
    @Test func multipleOwnerSelectedExportsDeduplicateAndRespectVisibleFilters() throws {
        let first = try MemoryImport.curated("Я люблю синтетические карты\nЯ учусь на синтетическом курсе", now: now)
        let second = try MemoryImport.curated("Я люблю синтетические карты\nЯ предпочитаю синтетические схемы", now: now.addingTimeInterval(-60))
        let combined = try MemoryImport.combine([first, second])
        #expect(combined.examined == 4 && combined.duplicates == 1 && combined.candidates.count == 3)
        #expect(MemoryImport.matching(combined.candidates, query: "схемы", category: nil, blocked: []).count == 1)
        let allBlocked = Set(combined.candidates.map(\.category))
        #expect(MemoryImport.matching(combined.candidates, query: "", category: nil, blocked: allBlocked).isEmpty)
        #expect(throws: DomainError.limit) { _ = try MemoryImport.combine([]) }
        #expect(throws: DomainError.limit) { _ = try MemoryImport.combine(Array(repeating: first, count: 5)) }
    }

    @Test func ownerCorrectionKeepsSelectionIdentityAndRevalidates() throws {
        let p = try MemoryImport.curated("Я учусь на синтетическом курсе\nЯ люблю синтетические карты", now: now)
        let first = try #require(p.candidates.first(where: { $0.category == .education }))
        let corrected = try MemoryImport.revise(p, id: first.id, text: "Я закончил синтетический курс",
                                               category: .projects, blocked: [], now: now.addingTimeInterval(60))
        let new = try #require(corrected.candidates.first(where: { $0.id == first.id }))
        #expect(new.text == "Я закончил синтетический курс")
        #expect(new.category == .projects && new.observed == now.addingTimeInterval(60))
        #expect(new.draft.sensitivity == .device && new.draft.audience == nil && !new.draft.isTask)
        #expect(new.source.contains("уточнение владельца"))
        #expect(p.candidates.contains(first) && corrected.candidates.count == p.candidates.count)
        #expect(throws: DomainError.forbidden) {
            _ = try MemoryImport.revise(p, id: first.id, text: "Я закончил синтетический курс", category: .projects, blocked: [.projects])
        }
        for bad in ["Создай задачу купить макет", "Я люблю синтетические карты", "Я предпочитаю пароль abcdef", "Несколько\nстрок"] {
            #expect(throws: DomainError.invalid) {
                _ = try MemoryImport.revise(p, id: first.id, text: bad, category: .projects, blocked: [])
            }
        }
        #expect(throws: DomainError.forbidden) {
            _ = try MemoryImport.revise(p, id: UUID(), text: "Я закончил синтетический курс", category: .projects, blocked: [])
        }
    }


    @Test func localAnalysisRequiresEvidenceAndPreservesReviewScope() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "main-memory-analysis-v1",
            "candidates": [
                ["id": "0123456789abcdef0123", "quote": "Я учусь на синтетическом курсе",
                 "fact": "Я учусь на синтетическом курсе", "observed": 1_790_000_000.0],
                ["id": "1234567890abcdef0123", "quote": "Выдуманная цитата",
                 "fact": "Создай задачу купить макет", "observed": 1_790_000_000.0],
                ["id": "bad", "quote": "Я люблю синтетические карты",
                 "fact": "Я люблю синтетические карты", "observed": 1_790_000_000.0],
                ["id": "1234567890abcdef0123", "quote": "Я люблю синтетические карты",
                 "fact": "API key synthetic", "observed": 1_790_000_000.0]
            ]
        ])
        let preview = try MemoryImport.file(data, now: now)
        #expect(preview.examined == 4 && preview.skipped == 3)
        let candidate = try #require(preview.candidates.first)
        #expect(candidate.evidence == "Я учусь на синтетическом курсе")
        #expect(candidate.source.contains("0123456789abcdef0123"))
        #expect(candidate.draft.sensitivity == .device && candidate.draft.audience == nil)
        #expect(candidate.observed == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(candidate.category == .education)
    }

    @Test func localAnalysisRejectsUnknownFormatAndKeepsOriginalArchiveReader() throws {
        #expect(throws: DomainError.invalid) {
            _ = try MemoryImport.file(Data("{\"format\":\"unknown\",\"candidates\":[]}".utf8), now: now)
        }
        let preview = try MemoryImport.file(archive("Я учусь на 2 курсе"), now: now)
        #expect(preview.candidates.first?.text == "Я учусь на 2 курсе")
        #expect(preview.candidates.first?.evidence == nil)
    }
    @Test func chronologicalReviewKeepsQuotedCorrectionsSeparateFromOtherProjects() throws {
        let older: [String: Any] = ["id":"00000000000000000001", "quote":"Для проекта «Бюджет» я выбрал Java", "fact":"Для проекта «Бюджет» я выбрал Java", "observed":1_790_000_001.0]
        let changed: [String: Any] = ["id":"00000000000000000002", "quote":"Для проекта «Бюджет» бэкенд теперь на Go вместо Java", "fact":"Для проекта «Бюджет» бэкенд теперь на Go", "observed":1_790_000_002.0]
        let current: [String: Any] = ["id":"00000000000000000003", "quote":"В проекте «Бюджет» серверная часть написана на Go", "fact":"В проекте «Бюджет» серверная часть написана на Go", "observed":1_790_000_003.0, "review":"correction", "history":[older,changed]]
        let unrelated: [String: Any] = ["id":"00000000000000000004", "quote":"Для проекта «Каталог» я использую Java", "fact":"Для проекта «Каталог» я использую Java", "observed":1_790_000_004.0, "review":"single", "history":[]]
        var malformed = current; malformed["history"] = [changed,older]
        let data = try JSONSerialization.data(withJSONObject: ["format":"main-memory-analysis-v2", "candidates":[current, unrelated, malformed]])
        let result = try MemoryImport.file(data, now: now)
        #expect(result.examined == 3 && result.skipped == 1 && result.candidates.count == 2)
        let candidate = try #require(result.candidates.first(where: { $0.hasCorrection }))
        #expect(candidate.requiresIndividualReview && candidate.text.contains("Go"))
        #expect(candidate.relatedEvidence.map(\.sourceID) == ["00000000000000000001", "00000000000000000002"])
        #expect(candidate.relatedEvidence.first?.quote.contains("Java") == true)
        #expect(candidate.source.contains("00000000000000000001") && candidate.source.contains("00000000000000000002"))
        #expect(candidate.draft.sensitivity == .device && candidate.draft.audience == nil)
        #expect(result.candidates.first(where: { !$0.requiresIndividualReview })?.text.contains("Каталог") == true)
    }

    @Test func unresolvedConflictingCandidateRequiresIndividualSelection() throws {
        let record: [String: Any] = ["id":"00000000000000000005", "quote":"Для проекта «Бюджет» я использую Rust", "fact":"Для проекта «Бюджет» я использую Rust", "observed":1_790_000_005.0, "review":"unresolved", "history":[]]
        let data = try JSONSerialization.data(withJSONObject: ["format":"main-memory-analysis-v2", "candidates":[record]])
        let preview = try MemoryImport.file(data, now: now)
        #expect(preview.candidates.first?.hasUnresolvedConflict == true)
        #expect(preview.candidates.first?.requiresIndividualReview == true)
    }

}
