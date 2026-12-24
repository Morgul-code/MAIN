import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct GuardedSearchTests {
    private struct Input: Decodable {
        struct Item: Decodable { let q: String }
        let facts: [String]
        let cases: [Item]
    }

    // Only the harness enables local inference. No answer key is decoded here.
    @Test func retrieval() async throws {
        let search = MemorySearch()
        guard ProcessInfo.processInfo.environment["MAIN_M33_RUN"] == "final" else {
            let rows = try Examples().snapshot([Draft("Я люблю техно")]).records
            let http = StubHTTP()
            let context = await MemorySearch(http: http).context("Ты любишь техно?", records: rows, mode: .local)
            #expect(context == .empty && http.sent.isEmpty)
            return
        }
        let offset = Int(ProcessInfo.processInfo.environment["M33_OFFSET"] ?? "0") ?? 0
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("docs/M3.3_MEMORY_BLIND.json")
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
        for (i, query) in data.cases.enumerated().dropFirst(offset) {
            let start = DispatchTime.now().uptimeNanoseconds
            let evidence = await search.context(query.q, records: state.records, mode: .local, useVectors: true)
            let micros = (DispatchTime.now().uptimeNanoseconds - start) / 1000
            let result = try #require(evidence)
            let allowed = PersonalContext.allowed(query.q, records: state.records, mode: .local, audience: nil, now: Date())
            if allowed.isEmpty {
                try #require(!search.usedVectors && result == .empty)
                print("GATED33 \(i)")
            } else {
                try #require(search.usedVectors && search.indexed == allowed.count)
            }
            let ids = try result.ids.map { id in try #require(state.records.firstIndex { $0.id == id }) }
            #expect(ids.count <= 4 && Set(ids).count == ids.count)
            print("RETRIEVE33 \(i) \(micros) \(result.clarification != nil ? 1 : 0) \(ids)")
        }
    }

}
