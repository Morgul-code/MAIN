import Foundation
import MainDomain
import Testing
@testable import MainCore

// Offline checks of the recorded evidence and client boundaries. No new model evaluation.
@MainActor struct Audit32TraceTests {
    private struct Trace: Decodable {
        struct Item: Decodable {
            let n, history, context: Int
            let question, excerpt: String
            let tokens: Int?
        }
        let route, sha256, first, corrected, citation: String
        let synthetic: Bool
        let events: [String]
        let turns: [Item]
    }

    private func read(_ name: String) throws -> Trace {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("docs/M3.2_\(name)_RESULTS.json"))
        #expect(!String(decoding: data, as: UTF8.self).contains("M31_BLOCK_"))
        return try JSONDecoder().decode(Trace.self, from: data)
    }

    @Test func recordedSeriesAreComparableAndIdentifyPartialTurn() throws {
        let local = try read("LOCAL"), live = try read("LIVE")
        #expect(local.synthetic && live.synthetic && live.sha256 == local.sha256)
        #expect(local.route == "local" && live.route == "live")
        #expect(local.turns.map(\.question) == live.turns.map(\.question))
        for trace in [live, local] {
            #expect(trace.turns.map(\.n) == Array(1...10))
            #expect(trace.turns.map(\.history) == [0,0,1,2,3,4,4,4,3,0])
            #expect(trace.turns.map(\.context) == [1,0,0,0,0,0,0,2,0,0])
            #expect(trace.events.contains { $0.hasPrefix("shield=local") && $0.contains("cloudDelta=0") })
            let answer = try #require(trace.turns.first { $0.n == 8 }?.excerpt)
            #expect(answer.contains("18:20") && answer.contains("Вяз"))
            #expect(!answer.contains("ЛИЛОВЫЙ") && !answer.contains("16:00"))
        }
        #expect(live.events.contains("cancel=after-first-delta partialExcluded=true cloudStreamsCancelled=1"))
        #expect(live.events.filter { $0.hasPrefix("revoked=true clean=true") }.count == 2)
        #expect(live.events.contains("reauth=same-registration history=0"))
        #expect(live.turns.filter { $0.tokens == nil }.map(\.n) == [9])
        #expect(live.turns.compactMap(\.tokens).reduce(0,+) == 8849)
        #expect(local.turns.allSatisfy { $0.tokens == nil })
    }

    @Test func replayRecordedExcerptsCannotCreateActionOrLeakContext() async throws {
        let trace = try read("LIVE"), http = StubHTTP(), gate = try AuditGate(limit: 10)
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http, audit: gate)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let chat = Dialogue(plan)
        var history: [Exchange] = []
        for turn in trace.turns {
            if turn.n == 3 { chat.invalidatePersonalContext() }
            if turn.n == 10 {
                try plan.select(0)
                plan.allowIncludedUsage(true)
                try http.catalog()
                try await plan.loadModels()
                history = []
                #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
            }
            let facts = turn.n == 1 ? [trace.first] : turn.n == 8 ? [trace.corrected, trace.citation] : []
            let records = try Examples().snapshot(facts.map { line in
                var row = Draft(line)
                row.audience = plan.audience
                return row
            }).records
            let context = PersonalContext.retrieve(turn.question, records: records, mode: .cloud, audience: plan.audience)
            #expect(context.ids.count == turn.context, "turn \(turn.n), got \(context.ids.count), clarification \(context.clarification != nil)")
            // Historical trace assertions above remain frozen. Current
            // replay selects the last four eligible pairs (not slots).
            let permitted = Array(history.filter { $0.contextCount == 0 && $0.state == .complete }.suffix(4))
            try gate.authorize(plan, question: turn.question, context: context, history: permitted)
            let bytes = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta",
                                                                      "delta": turn.excerpt])
            http.linesToSend = ["data: " + String(decoding: bytes, as: UTF8.self),
                                #"data: {"type":"response.completed"}"#]
            chat.draft = turn.question
            await chat.send(personal: context, onFirstDelta: { if turn.n == 9 { chat.stop() } })?.value
            let last = try #require(chat.exchanges.last)
            #expect(last.prompt == turn.question && last.answer == turn.excerpt && last.receipt == nil)
            #expect(last.state == (turn.n == 9 ? .failed(.cancelled) : .complete))
            #expect(!SavedDialogue.eligible(chat, confidential: false).contains { pair in
                pair.id == last.id && (turn.n == 9 || turn.context > 0)
            })
            if turn.n != 1 { history.append(last) }
        }
        #expect(gate.attempted == 10 && gate.remaining == 0 && http.sent.count == 12)
    }

    @Test func longHistoryWindowExcludesControlMessagesAndPreviousSession() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        let chat = Dialogue(plan)
        http.linesToSend = [#"data: {"type":"response.output_text.delta","delta":"Тестовый ответ"}"#,
                            #"data: {"type":"response.completed"}"#]
        var prior: [String?] = []
        for n in 1...64 {
            if n == 1 || n == 20 {
                try plan.select(0)
                plan.allowIncludedUsage(true)
                try http.catalog()
                try await plan.loadModels()
                prior = []
            }
            if n.isMultiple(of: 7) {
                chat.localReply("Только на Mac", "Локальное сообщение")
                prior.append(nil)
            }
            let question = "Синтетический вопрос номер \(n)"
            chat.draft = question
            await chat.send()?.value
            let body = try #require(http.sent.last?.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let turns = try #require(json["input"] as? [[String: String]])
            let queries = turns.filter { $0["role"] == "user" }.compactMap { $0["content"] }
            #expect(queries == Array(prior.compactMap { $0 }.suffix(4)) + [question])
            #expect(!String(decoding: body, as: UTF8.self).contains("Локальное сообщение"))
            prior.append(question)
        }
        let archive = SavedDialogue.eligible(chat, confidential: false)
        #expect(archive.map(\.question) == Array(prior.compactMap { $0 }.suffix(40)))
    }
}
