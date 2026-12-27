import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct AuditGateTests {
    @Test func noImplicitCallsAndNoPersistentLogin() async throws {
        let disk = MemoryVault(), isolated = AuditVault(disk)
        let session = try #require(MemoryVault.signedIn().saved)
        try isolated.save(session)
        let stored = try #require(try isolated.load())
        #expect(stored.hostID == session.hostID && stored.current?.client == session.current?.client)
        #expect(stored.current?.login == nil && stored.current?.rememberConsent == nil)
        #expect(throws: Failure.budget) { try AuditGate(limit: 0) }
        #expect(throws: Failure.budget) { try AuditGate(limit: 11) }
        let http = StubHTTP(), gate = try AuditGate(limit: 2)
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http, audit: gate)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let question = "Синтетическая реплика"
        let turn = Turn(role: .user, content: question)
        await #expect(throws: Failure.budget) { try await plan.stream([turn]) { _ in } }
        #expect(throws: Failure.identity) { try gate.authorize(plan, question: "M31_BLOCK_" + UUID().uuidString) }
        try gate.authorize(plan, question: question)
        await #expect(throws: Failure.identity) { try await plan.stream([turn,turn]) { _ in } }
        #expect(http.sent.count == 1 && gate.attempted == 0)
        try gate.authorize(plan, question: question)
        http.error = CancellationError()
        await #expect(throws: Failure.cancelled) { try await plan.stream([turn]) { _ in } }
        #expect(gate.attempted == 1 && gate.extractions == 0)
        http.error = nil
        let text = "Обычно разбираю задачи утром"
        try gate.authorize(plan, question: text, extract: true)
        http.linesToSend = [#"data: {"type":"error","code":"subscription_sharing_usage_limit_exceeded"}"#]
        await #expect(throws: Failure.quota) { try await CandidateReader.propose(text, using: plan, confidential: false) }
        #expect(gate.remaining == 0 && gate.extractions == 1 && http.sent.count == 3 && plan.paused)
        #expect(throws: Failure.budget) { try gate.authorize(plan, question: question) }
    }

    @Test func transmittedProjectionAndCorrectionOnB() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let a = try lab.workspace(lab.server()), b = try lab.workspace(lab.server(), client: "B")
        await a.sync()
        let http = StubHTTP(), gate = try AuditGate(limit: 1)
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http, audit: gate)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let audience = try #require(plan.audience)
        let prefix = "Созвон команды Бриз "
        let input = "Когда созвон команды Бриз?"
        let marker = "M31_BLOCK_" + UUID().uuidString
        func shared(_ value: String) -> Draft {
            var d = Draft(prefix + value)
            d.audience = audience
            d.source = marker
            return d
        }
        func add(_ d: Draft) async throws -> UUID {
            let proof = try a.propose(.init(.remember, data: d))
            try await a.confirm(proof)
            return proof.operation.target
        }
        func retrieve() -> PersonalContext {
            PersonalContext.retrieve(input, records: a.usableRecords, mode: .cloud, audience: audience)
        }
        let early = try await add(shared("по средам в 14:00"))
        let late = try await add(shared("по средам в 16:00"))
        let chat = Dialogue(plan)
        chat.draft = input
        #expect(retrieve().clarification != nil)
        #expect(chat.send(personal: retrieve()) == nil && http.sent.count == 1)
        await b.sync()
        var stale = try #require(b.record(early)?.current)
        stale.confidence = .outdated
        stale.audience = nil
        try await b.confirm(b.propose(.init(.revise, data: stale, existing: b.record(early))))
        var new = shared("по средам в 17:00")
        new.confidence = .verified
        try await b.confirm(b.propose(.init(.revise, data: new, existing: b.record(late))))
        await a.sync()
        #expect(a.record(late)?.revision == 2 && retrieve().ids == [late])
        for i in 0...6 {
            var d = shared(marker + String(i))
            switch i {
            case 0: d.audience = nil; d.sensitivity = .device
            case 1: d.audience = nil; d.sensitivity = .sensitive
            case 2: d.category = .projects
            case 3: d.review = Date().addingTimeInterval(-3600)
            case 4: d.audience = String(repeating: "a", count: 64)
            case 5: d.confidence = .disputed
            default: d.audience = nil; d.localContext = false
            }
            _ = try await add(d)
        }
        var grants = Grants()
        grants.blockedContext = [.projects]
        try a.allow(grants)
        await a.offline()
        _ = try await add(shared(marker + "pending"))
        #expect(retrieve() == .empty)
        await a.sync()
        #expect(a.queue.count == 1 && a.connected)
        let context = retrieve()
        #expect(context.ids == [late] && !context.payload.contains(marker))
        try gate.authorize(plan, question: input, context: context)
        http.linesToSend = [#"data: {"type":"response.output_text.delta","delta":"17:00"}"#,
                            #"data: {"type":"response.completed"}"#]
        chat.draft = input
        await chat.send(personal: context)?.value
        #expect(chat.exchanges.last?.state == .complete && gate.attempted == 1 && http.sent.count == 2)
        let sent = String(decoding: try #require(http.sent.last?.httpBody), as: UTF8.self)
        let wire = try #require(JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        let turns = try #require(wire["input"] as? [[String: String]])
        let sentInput = turns.compactMap { $0["content"] }.joined(separator: "\n")
        #expect(sentInput.contains("17:00") && !sentInput.contains("14:00") && !sentInput.contains("16:00") && !sent.contains(marker))
        let system = try #require(wire["instructions"] as? String)
        #expect(system.hasPrefix(Persona.baselineInstructions) && system.contains("Снимок даты устройства при подготовке запроса:"))
        #expect(system.contains("не проверка времени в интернете"))
        let source = try #require(chat.exchanges.last?.sources.first)
        #expect(source.id == late && source.reference.contains("версия 2") && source.provenance.contains(marker))
        #expect(!source.tentative && source.label.contains("Подтверждено"))
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        try await b.confirm(b.propose(.init(.forget, existing: b.record(late))))
        await a.sync()
        chat.invalidatePersonalContext()
        #expect(retrieve() == .empty && a.record(late) == nil && chat.exchanges.isEmpty && a.queue.count == 1)
    }

    // Replay the eight flattened texts through synthetic SSE. Never contact an endpoint.
    // The two extraction results were recorded as metadata only and are not replayed here.
    @Test func capturedAnswerCompatibilityOnCurrentClient() async throws {
        struct Run: Decodable {
            struct Call: Decodable {
                let model: String
                let sourceVersions: [String]
                let syntheticAnswer: String?
                let totalTokens: Int
            }
            let calls: [Call]
        }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("docs/M3.1_LIVE_RESULTS.json")
        let fixture = try JSONDecoder().decode(Run.self, from: Data(contentsOf: file))
        #expect(fixture.calls.count == 10 && fixture.calls.map(\.totalTokens).reduce(0,+) == 6048)
        let http = StubHTTP(), gate = try AuditGate(limit: 8)
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http, audit: gate)
        try plan.restore()
        plan.allowIncludedUsage(true)
        let labels = Array(Set(fixture.calls.map(\.model))).sorted()
        try http.enqueue(["models": labels.enumerated().map {
            ["slug": "fixture-\($0.offset)", "display_name": $0.element, "visibility": "list"]
        }])
        try await plan.loadModels()
        let audience = try #require(plan.audience)
        let chat = Dialogue(plan)
        var fact = Draft("Созвон команды Бриз по средам в 17:00")
        fact.confidence = .verified
        fact.audience = audience
        var guess = Draft("Учиться утром мне, возможно, легче", kind: .hypothesis)
        guess.confidence = .tentative
        guess.verification = "Сравнить результаты одинаковых занятий утром и вечером"
        guess.audience = audience
        let rows = try Examples().snapshot([fact, guess]).records
        for call in fixture.calls {
            guard let text = call.syntheticAnswer else { continue }
            let model = try #require(plan.models.first { $0.display_name == call.model })
            plan.choose(model)
            chat.reset()
            let hypothesis = call.sourceVersions.first == "morning@1"
            let prompt = call.sourceVersions.isEmpty ? "Контрольная реплика" :
                (hypothesis ? "Мне правда легче учиться утром?" : "Когда созвон команды Бриз?")
            let context = PersonalContext.retrieve(prompt, records: rows, mode: .cloud, audience: audience)
            #expect(context.ids.count == call.sourceVersions.count)
            try gate.authorize(plan, question: prompt, context: context)
            var remaining = text[...]
            http.linesToSend = []
            while !remaining.isEmpty {
                let delta = remaining.prefix(11)
                let bytes = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta",
                                                                         "delta": String(delta)])
                http.linesToSend.append("data: " + String(decoding: bytes, as: UTF8.self))
                remaining = remaining.dropFirst(delta.count)
            }
            http.linesToSend.append(#"data: {"type":"response.completed"}"#)
            chat.draft = prompt
            await chat.send(personal: context)?.value
            let exchange = try #require(chat.exchanges.last)
            #expect(exchange.state == .complete && !exchange.withheld && exchange.answer == text)
            #expect(exchange.sources.count == context.ids.count)
            #expect(exchange.sources.contains(where: \.tentative) == hypothesis)
            if !context.ids.isEmpty { #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty) }
        }
        #expect(gate.attempted == 8 && gate.remaining == 0 && http.sent.count == 9)
    }
}
