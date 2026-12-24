import CryptoKit
import Foundation
import MainDomain
import Testing
@testable import MainCore

// Production retrieval sees only facts and query strings. The separate scorer owns the labels.
struct Audit32MemoryTests {
    struct Corpus: Decodable {
        struct Query: Decodable { let q: String }
        let facts: [String]
        let cases: [Query]
    }
    @Test func blindPredictions() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        func checked(_ name: String, _ hash: String) throws -> Data {
            let bytes = try Data(contentsOf: root.appendingPathComponent(name))
            try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == hash)
            return bytes
        }
        let input = try checked("docs/M3.2_MEMORY_BLIND.json",
                                "79c5ede42a2dda1c4515e0a56a51e1f89d90f3e47137e800ccb71088430faad2")
        // The original scorer and predictions remain immutable. The corpus is development data from M3.3.
        _ = try checked("docs/M3.2_MEMORY_RESULTS.json",
                        "da8faa6deaae61b7d2cb6a69238a89e72fc894bf8a02b0ea7f184d0beb4e67b4")
        let data = try JSONDecoder().decode(Corpus.self, from: input)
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
            let now = f.now, start = DispatchTime.now().uptimeNanoseconds
            let evidence = PersonalContext.retrieve(query.q, records: state.records, mode: .local, now: now)
            let micros = (DispatchTime.now().uptimeNanoseconds - start) / 1000
            let ids = try evidence.ids.map { id in try #require(state.records.firstIndex { $0.id == id }) }
            #expect(ids.count <= 4 && Set(ids).count == ids.count)
            print("BLIND32 \(i) \(micros) \(evidence.clarification != nil ? 1 : 0) \(ids)")
        }
    }
}
