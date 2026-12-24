import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct Audit33Tests {
    private struct Input: Decodable {
        struct Item: Decodable { let q: String }
        let facts: [String]
        let cases: [Item]
    }

    // Only the harness enables local inference. No answer key is decoded here.
    @Test func retrieval() async throws {
        let run = ProcessInfo.processInfo.environment["MAIN_M33_RUN"] ?? "offline"
        let search = MemorySearch()
        if run == "scale" {
            try await scale(search)
            return
        }
        let final = run == "final" || run == "final-lexical"
        let vectors = run == "dev" || run == "final"
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("docs/M3.\(final ? 3 : 2)_MEMORY_BLIND.json")
        let data = try JSONDecoder().decode(Input.self, from: Data(contentsOf: file))
        let f = Examples()
        var state = Snapshot(owner: f.keys.owner)
        for (i, text) in data.facts.enumerated() {
            let id = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", i+1)))
            let op = Mutation(.remember, data: Draft(text), target: id)
            let approval = try PolicyEngine.review(op, snapshot: state, grants: Grants(), now: f.now)
            try PolicyEngine.apply(Approved(approval, key: f.keys.service), to: &state, grants: Grants(),
                                   key: f.keys.service, now: f.now)
        }
        try #require(state.records.compactMap { $0.current?.text } == data.facts)
        for (i, query) in data.cases.enumerated() {
            let start = DispatchTime.now().uptimeNanoseconds
            let evidence = await search.context(query.q, records: state.records, mode: .local, useVectors: vectors)
            let micros = (DispatchTime.now().uptimeNanoseconds - start) / 1000
            let result = try #require(evidence)
            try #require(!vectors || search.usedVectors && search.indexed == data.facts.count)
            let ids = try result.ids.map { id in try #require(state.records.firstIndex { $0.id == id }) }
            #expect(ids.count <= 4 && Set(ids).count == ids.count)
            print("RETRIEVE33 \(i) \(micros) \(result.clarification != nil ? 1 : 0) \(ids)")
        }
    }

    private func scale(_ search: MemorySearch) async throws {
        let topics = ["Иллюстрация к каталогу", "Отчёт по курсу статистики", "Выступление на фестивале",
                      "Покупка билетов", "Ремонт инструмента", "Летняя практика", "Тренировка в зале",
                      "Стажировка по аналитике", "Заявка на конкурс", "Подбор материалов"]
        let rows = try Examples().snapshot((0..<2000).map { i in
            Draft("\(topics[i % topics.count]) для проекта \(10000+i) запланирована на неделю \(1+i%51).")
        }).records
        for n in [50, 250, 1000, 2000] {
            search.clear()
            let sample = Array(rows.prefix(n))
            var times = [Int](), top = 0
            for i in 0...21 {
                let j = (17 + i*137) % n
                let t = DispatchTime.now().uptimeNanoseconds
                let result = await search.context("Что запланировано для проекта \(10000+j)?", records: sample, mode: .local)
                times.append(Int((DispatchTime.now().uptimeNanoseconds - t)/1000))
                try #require(search.usedVectors && search.indexed == n)
                if result?.ids.first == rows[j].id { top += 1 }
            }
            let sorted = times.dropFirst().sorted()
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print("SCALE33 \(n) \(times[0]) \(sorted[10]) \(sorted[19]) \(usage.ru_maxrss) \(top) \(search.indexed * MemorySearch.dimension * 4)")
        }
    }
}
