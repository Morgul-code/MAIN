import Foundation
import MainDomain
import Testing
@testable import MainCore

// Separate prospective experiment. Existing frozen M3.3 files remain unchanged.
@MainActor struct DotFirstPersonHybridTests {
    private struct Input: Decodable {
        struct Case: Decodable { let q: String }
        let facts: [String]
        let cases: [Case]
    }

    @Test func firstPerson() async throws {
        guard ProcessInfo.processInfo.environment["MAIN_DOT_HYBRID"] == "1" else { return }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let dataset: String
        switch ProcessInfo.processInfo.environment["MAIN_DOT_DATASET"] {
        case "review": dataset = ""
        case "third": dataset = "docs/DOT_M33_THIRD_HOLDOUT.json"
        case "second": dataset = "docs/DOT_M33_SECOND_HOLDOUT.json"
        default: dataset = "docs/DOT_M33_FIRST_PERSON_HOLDOUT.json"
        }
        let url: URL
        if dataset.isEmpty {
            let path = try #require(ProcessInfo.processInfo.environment["MAIN_DOT_REVIEW_INPUT"])
            try #require(path.hasPrefix("/"))
            url = URL(fileURLWithPath: path)
        } else {
            url = root.appendingPathComponent(dataset)
        }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        try #require(attributes.isRegularFile == true)
        try #require((attributes.fileSize ?? Int.max) <= 1_000_000)
        let bytes = try Data(contentsOf: url)
        try #require(bytes.count <= 1_000_000)
        let data = try JSONDecoder().decode(Input.self, from: bytes)
        try #require(data.facts.count <= 200 && data.cases.count <= 250)
        let f = Examples()
        let rows = try f.snapshot(data.facts.map { Draft($0) }).records
        let search = MemorySearch()
        for (i, query) in data.cases.enumerated() {
            let start = DispatchTime.now().uptimeNanoseconds
            let evidence = await search.context(query.q, records: rows, mode: .local, useVectors: true)
            let result = try #require(evidence)
            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1000
            let allowed = PersonalContext.allowed(query.q, records: rows, mode: .local, audience: nil, now: Date())
            if allowed.isEmpty {
                try #require(!search.usedVectors && result == .empty)
                print("DOTGATED \(i)")
            } else {
                try #require(search.usedVectors && search.indexed == allowed.count)
            }
            let ids = try result.ids.map { id in try #require(rows.firstIndex { $0.id == id }) }
            try #require(ids.count <= 4 && Set(ids).count == ids.count)
            print("DOTRETRIEVE \(i) \(elapsed) \(result.clarification != nil ? 1 : 0) \(ids)")
        }
    }
}
