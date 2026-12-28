import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
#if os(macOS)
import MainDomain
#endif
@testable import MainCore

@MainActor private final class GeminiMock: Transport {
    var responses: [Reply] = []
    var requests: [URLRequest] = []
    var delay = false
    var failure: URLError?
    var streamCalls = 0
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        if delay { try await Task.sleep(for: .seconds(30)) }
        if let failure { throw failure }
        guard !responses.isEmpty else { throw URLError(.notConnectedToInternet) }
        return responses.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        streamCalls += 1; throw URLError(.unsupportedURL)
    }
    func enqueue(_ value: Any, status: Int = 200) throws {
        responses.append(.init(status: status, body: try JSONSerialization.data(withJSONObject: value)))
    }
}

@MainActor struct GeminiProbeTests {
    private var syntheticKey: String { "fixture-" + UUID().uuidString }
    private func response(_ model: GeminiProbe.Model, text: String = "OK", finish: String = "STOP") -> [String: Any] {
        ["modelVersion": model.rawValue, "candidates": [["finishReason": finish,
          "content": ["role": "model", "parts": [["thought": true, "text": "not output"], ["text": text, "thoughtSignature": "ignored"]]]]],
         "usageMetadata": ["totalTokenCount": 5]]
    }
    @Test func explicitConsentAndKeyValidationBlockEveryCall() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        await #expect(throws: GeminiProbe.Issue.consent) { try await probe.send(model: .lite, example: .connection, key: key, confirmedFree: false) }
        for invalid in ["", "small", key + "\n", key + " ", key + "\"", String(repeating: "A", count: 513)] {
            await #expect(throws: GeminiProbe.Issue.invalidKey) { try await probe.send(model: .lite, example: .connection, key: invalid, confirmedFree: true) }
        }
        #expect(http.requests.isEmpty && http.streamCalls == 0)
    }
    @Test func fixedExamplesOnlyAndModelSpecificHTTPSRequests() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        for model in GeminiProbe.Model.allCases {
            for example in GeminiProbe.Example.allCases {
                try http.enqueue(response(model))
                let result = try await probe.send(model: model, example: example, key: key, confirmedFree: true)
                #expect(result.model == model && result.text == "OK" && result.tokens == 5)
                let req = try #require(http.requests.last)
                #expect(req.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):generateContent")
                #expect(req.httpMethod == "POST")
                #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == key)
                #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
                #expect(req.timeoutInterval == 45)
                let body = try #require(req.httpBody)
                #expect(!String(decoding: body, as: UTF8.self).contains(key))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(Set(json.keys) == ["contents", "generationConfig"])
                let contents = try #require(json["contents"] as? [[String: Any]])
                #expect(contents.count == 1 && contents.first?["role"] as? String == "user")
                let parts = try #require(contents.first?["parts"] as? [[String: String]])
                #expect(parts == [["text":example.prompt]])
                let config = try #require(json["generationConfig"] as? [String: Int])
                #expect(config == ["temperature":0,"maxOutputTokens":512])
            }
        }
        #expect(http.requests.count == GeminiProbe.Model.allCases.count * GeminiProbe.Example.allCases.count)
        #expect(http.streamCalls == 0)
    }
    @Test func usageTelemetryRecordsOnlyGenerationAndPreservesWireUsage() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        let gemini = GeminiChatProvider(probe: probe)
        try gemini.configure(key: key)
        let turn = [MainCore.Turn(role: .user, content: "Синтетический вопрос")]
        await #expect(throws: Failure.geminiBudget) { try await gemini.stream(turn) { _ in } }
        #expect(http.requests.isEmpty && gemini.telemetry.summaries.isEmpty)
        gemini.allowFree(true)
        var wire = response(.lite)
        wire["usageMetadata"] = ["promptTokenCount": 11, "candidatesTokenCount": 4,
                                 "thoughtsTokenCount": 2, "totalTokenCount": 17]
        try http.enqueue(wire)
        let prepared = try gemini.prepare(turn)
        try gemini.approve(prepared)
        try await gemini.stream(turn) { _ in }
        try http.enqueue(["error": ["message": "synthetic"]], status: 429)
        try gemini.approve(try gemini.prepare(turn))
        await #expect(throws: Failure.geminiQuota) { try await gemini.stream(turn) { _ in } }
        let row = try #require(gemini.telemetry.summaries.first)
        #expect(row.module == .chat && row.totals.attempted == 2 && row.totals.completed == 1 && row.totals.failed == 1)
        #expect(row.totals.inputTokens == 11 && row.totals.outputTokens == 4 &&
            row.totals.totalTokens == 17 && row.totals.reasoningTokens == 2 && row.totals.unknownTotal == 1)
        #expect(row.totals.unknownCost == 2 && http.requests.count == 2)
    }

    @Test func statusesAndErrorsNeverRetryOrExposeRawProviderBody() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        let cases: [(Int, GeminiProbe.Issue)] = [(400,.rejected),(401,.rejected),(403,.rejected),(404,.unsupported),
            (429,.quota),(503,.unavailable),(302,.invalidResponse),(500,.invalidResponse)]
        for (code,issue) in cases {
            let before = http.requests.count
            try http.enqueue(["error":["message":key]], status: code)
            await #expect(throws: issue) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
            #expect(http.requests.count == before+1)
            #expect(!issue.message.contains(key))
        }
        http.failure = URLError(.serverCertificateUntrusted)
        await #expect(throws: GeminiProbe.Issue.offline) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        #expect(http.requests.count == cases.count+1 && http.streamCalls == 0)
    }
    @Test func noPartialOutputWrongModelOrKeyEcho() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        let bad: [([String: Any], GeminiProbe.Issue)] = [
            (response(.flash), .invalidResponse),
            (response(.lite, text: "partial", finish: "MAX_TOKENS"), .incomplete),
            (response(.lite, text: key), .invalidResponse),
            (response(.lite, text: "\n  "), .invalidResponse),
            (["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["thought":true,"text":"private"]]]]]],.invalidResponse),
            (["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["functionCall":["name":"nothing"]]]]]]],.invalidResponse)
        ]
        for (value,issue) in bad {
            try http.enqueue(value)
            await #expect(throws: issue) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        }
        http.responses.append(.init(status:200,body:Data(repeating:65,count:256_001)))
        await #expect(throws: GeminiProbe.Issue.invalidResponse) { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        #expect(http.requests.count == bad.count+1)
    }
    @Test func cancellationAndConcurrentCallDoNotProduceAnotherRequest() async throws {
        let http = GeminiMock(), probe = GeminiProbe(http: http), key = syntheticKey
        http.delay = true
        let running = Task { try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true) }
        for _ in 0..<1000 where http.requests.isEmpty { await Task.yield() }
        #expect(http.requests.count == 1)
        await #expect(throws: GeminiProbe.Issue.busy) { try await probe.send(model:.flash,example:.plan,key:key,confirmedFree:true) }
        running.cancel()
        await #expect(throws: GeminiProbe.Issue.cancelled) { try await running.value }
        #expect(http.requests.count == 1)
        http.delay = false
        try http.enqueue(response(.lite))
        let result=try await probe.send(model:.lite,example:.connection,key:key,confirmedFree:true)
        #expect(result.text == "OK" && http.requests.count == 2)
    }
}

@MainActor struct GeminiLabTests {
    private let key = "fixture-test-credential"
    private func enqueue(_ http: GeminiMock, _ text: String, model: GeminiProbe.Model = .lite, status: Int = 200) throws {
        try http.enqueue(["modelVersion":model.rawValue,"candidates":[["finishReason":"STOP",
            "content":["role":"model","parts":[["text":text]]]]],"usageMetadata":["totalTokenCount":50]],status:status)
    }
    private func setup() -> (GeminiMock, GeminiLab) {
        let http = GeminiMock()
        return (http, GeminiLab(probe: GeminiProbe(http: http)))
    }
    @Test func dialogueCarriesApprovedTurnsAndExactPreviewWithoutKey() async throws {
        let (http, lab) = setup()
        let first = try lab.prepare(model:.lite,mode:.chat,question:"Люмен изучает вымышленную историю.")
        await #expect(throws: GeminiProbe.Issue.consent) { try await lab.submit(first,key:key,confirmedSyntheticFree:false) }
        #expect(http.requests.isEmpty && lab.turns.isEmpty)
        try enqueue(http, #"{"text":"Можно начать с карты."}"#)
        let answer = try await lab.submit(first,key:key,confirmedSyntheticFree:true)
        #expect(answer.response.contains("Можно начать с карты.") && answer.sources.isEmpty)
        let next = try lab.prepare(model:.lite,mode:.chat,question:"А затем?")
        #expect(next.prompt.contains(first.question) && next.prompt.contains("Можно начать с карты."))
        try enqueue(http, #"{"text":"Сравните два вымышленных маршрута."}"#)
        _ = try await lab.submit(next,key:key,confirmedSyntheticFree:true)
        let body = try #require(http.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with:body) as? [String:Any])
        let content = try #require(json["contents"] as? [[String:Any]])
        let parts = try #require(content.first?["parts"] as? [[String:String]])
        #expect(parts == [["text":next.prompt]] && !String(decoding:body,as:UTF8.self).contains(key))
        #expect(lab.turns.count == 2 && http.requests.count == 2)
        await #expect(throws:GeminiProbe.Issue.sessionExpired) { try await lab.submit(next,key:key,confirmedSyntheticFree:true) }
        #expect(http.requests.count == 2)
        #expect(throws:GeminiProbe.Issue.sessionExpired) { try lab.prepare(model:.flash,mode:.chat,question:"Новый провайдер?") }
        lab.reset()
        let reset = try lab.prepare(model:.flash,mode:.chat,question:"Новый диалог")
        #expect(!reset.prompt.contains(first.question) && lab.turns.isEmpty)
    }

    @Test func exactLocalValuesUnknownAndCompoundFollowup() async throws {
        let (http, lab) = setup()
        let a = try lab.prepare(model:.lite,mode:.memory,question:"Когда и где встреча Люмена?")
        try enqueue(http, #"{"slots":[{"subject":"lumen-meeting","property":"day"},{"subject":"lumen-meeting","property":"time"},{"subject":"lumen-meeting","property":"place"}]}"#)
        let t = try await lab.submit(a,key:key,confirmedSyntheticFree:true)
        #expect(t.sources.map(\.value) == ["четверг","17:20","зал Сигма"])
        #expect(t.response.contains("Интерпретация"))
        let b = try lab.prepare(model:.lite,mode:.memory,question:"А где у Веспера?")
        #expect(b.prompt.contains(a.question))
        try enqueue(http, #"{"slots":[{"subject":"vesper-meeting","property":"place"}]}"#)
        let missing = try await lab.submit(b,key:key,confirmedSyntheticFree:true)
        #expect(missing.sources.isEmpty && missing.response.contains("неизвестно"))
        let c = try lab.prepare(model:.lite,mode:.memory,question:"Сколько стоил велосипед Люмена?")
        try enqueue(http, #"{"slots":[{"subject":"lumen-bike","property":"price"}]}"#)
        let bike = try await lab.submit(c,key:key,confirmedSyntheticFree:true)
        #expect(bike.sources.isEmpty && !bike.response.contains("9000"))
    }

    @Test func rejectsFabricatedFieldsDuplicatesAndModelSuppliedFact() async throws {
        let (http, lab) = setup()
        let draft = try lab.prepare(model:.lite,mode:.memory,question:"Сколько стоил велосипед?")
        for invalid in [
            #"{"slots":[{"subject":"real-person","property":"price"}]}"#,
            #"{"slots":[{"subject":"lumen-bike","property":"unknown"}]}"#,
            #"{"slots":[{"subject":"lumen-bike","property":"price","value":"9000"}]}"#,
            #"{"slots":[{"subject":"lumen-bike","property":"price"},{"subject":"lumen-bike","property":"price"}]}"#,
            #"{"slots":[],"answer":"9000"}"#,
            "not JSON"
        ] {
            try enqueue(http,invalid)
            await #expect(throws:GeminiProbe.Issue.invalidResponse) { try await lab.submit(draft,key:key,confirmedSyntheticFree:true) }
            #expect(lab.turns.isEmpty)
        }
        try enqueue(http,#"{"slots":[]}"#)
        let turn = try await lab.submit(draft,key:key,confirmedSyntheticFree:true)
        #expect(turn.sources.isEmpty && turn.response.contains("Уточните"))
    }

    @Test func planningUsesLocalWindowsAndNeverAcceptsModelTime() async throws {
        let (http, lab) = setup()
        for (minutes, expected) in [(0,"Уточните"),(5,"09:00–09:05"),(30,"09:00–09:30"),(31,"10:15–10:46"),(45,"10:15–11:00"),(105,"10:15–12:00"),(106,"нет подходящего"),(180,"нет подходящего")] {
            let draft = try lab.prepare(model:.lite,mode:.plan,question:"Вымышленная задача на \(minutes) минут")
            try enqueue(http,"{\"minutes\":\(minutes)}")
            let turn = try await lab.submit(draft,key:key,confirmedSyntheticFree:true)
            #expect(turn.response.contains(expected) && turn.sources.isEmpty)
        }
        #expect(throws:GeminiProbe.Issue.invalidInput) { try lab.prepare(model:.lite,mode:.plan,question:"ещё") }
        lab.reset()
        let draft = try lab.prepare(model:.lite,mode:.plan,question:"45 минут")
        for invalid in [#"{"minutes":45,"start":"09:00"}"#,#"{"minutes":181}"#,#"{"minutes":true}"#,#"{"minutes":"45"}"#] {
            try enqueue(http,invalid)
            await #expect(throws:GeminiProbe.Issue.invalidResponse) { try await lab.submit(draft,key:key,confirmedSyntheticFree:true) }
        }
        #expect(lab.turns.isEmpty)
    }

    @Test func invalidInputKeyEchoAndResetWhileInFlight() async throws {
        let (http, lab) = setup()
        #expect(throws:GeminiProbe.Issue.invalidInput) { try lab.prepare(model:.lite,mode:.chat,question:"   ") }
        #expect(throws:GeminiProbe.Issue.invalidInput) { try lab.prepare(model:.lite,mode:.chat,question:String(repeating:"я",count:513)) }
        let secret = try lab.prepare(model:.lite,mode:.chat,question:key)
        await #expect(throws:GeminiProbe.Issue.invalidInput) { try await lab.submit(secret,key:key,confirmedSyntheticFree:true) }
        #expect(http.requests.isEmpty)
        let draft = try lab.prepare(model:.lite,mode:.chat,question:"Вымышленная история")
        try enqueue(http,#"{"text":"\u0066ixture-test-credential"}"#)
        await #expect(throws:GeminiProbe.Issue.invalidResponse) { try await lab.submit(draft,key:key,confirmedSyntheticFree:true) }
        #expect(lab.turns.isEmpty)
        http.delay = true
        let running = Task { try await lab.submit(draft,key:key,confirmedSyntheticFree:true) }
        for _ in 0..<1000 where http.requests.count < 2 { await Task.yield() }
        #expect(http.requests.count == 2)
        lab.reset()
        running.cancel()
        await #expect(throws:GeminiProbe.Issue.cancelled) { try await running.value }
        #expect(lab.turns.isEmpty)
        await #expect(throws:GeminiProbe.Issue.sessionExpired) { try await lab.submit(draft,key:key,confirmedSyntheticFree:true) }
        #expect(http.requests.count == 2)
    }
}

@MainActor struct GeminiChatProviderTests {
    private let key = "fixture-chat-credential"
    @Test func acceptsOnlyOneConsentedStructuredActionRequest() async throws {
        let http = GeminiMock(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        let action = try #require(ActionRequest.classify("Слушай добавим в список дел проверить макет завтра"))
        try provider.configure(key: key)
        await #expect(throws: Failure.geminiBudget) { try await provider.proposeAction(action) }
        #expect(http.requests.isEmpty)
        provider.allowFree(true)
        let answer = #"{"action":"create_task","title":"проверить макет","date":"завтра","replacement":"","duration":""}"#
        try http.enqueue(["modelVersion": GeminiProbe.Model.lite.rawValue, "candidates": [["finishReason": "STOP",
                          "content": ["role": "model", "parts": [["text": answer]]]]]])
        let raw = try await provider.proposeAction(action)
        #expect(raw == answer && http.requests.count == 1)
        let request = try #require(http.requests.first)
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["responseMimeType"] as? String == "application/json")
        #expect(config["responseJsonSchema"] != nil && config["maxOutputTokens"] as? Int == 512)
        let contents = try #require(body["contents"] as? [[String: Any]])
        #expect(contents.count == 1 && (contents[0]["parts"] as? [[String: String]])?.first?["text"] == action.prompt)
        #expect(!String(decoding: data, as: UTF8.self).contains(key))
        let ambiguous = try #require(ActionRequest.classify("Добавь задачу и перенеси задачу"))
        await #expect(throws: Failure.denied) { try await provider.proposeAction(ambiguous) }
        provider.allowFree(false)
        await #expect(throws: Failure.geminiBudget) { try await provider.proposeAction(action) }
        #expect(http.requests.count == 1)
    }

    @Test func agentPlanningOnlySendsReviewedNonpersonalGoalWithoutHistoryOrAttachments() async throws {
        let http = GeminiMock(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        try provider.configure(key: key)
        provider.allowFree(true)
        let goal = "Составь учебный план вымышленного сервиса"
        await #expect(throws: Failure.denied) { _ = try await provider.proposeAgentMission(goal, confirmedNonPersonal: false) }
        let address = ["fixture", "example.test"].joined(separator: "@")
        await #expect(throws: Failure.denied) {
            _ = try await provider.proposeAgentMission("Проверить " + address, confirmedNonPersonal: true)
        }
        #expect(http.requests.isEmpty)
        let output = #"[{"tool":"create_task","title":"Описать интерфейс"}]"#
        try http.enqueue(["modelVersion": GeminiProbe.Model.lite.rawValue, "candidates": [[
            "finishReason": "STOP", "content": ["role": "model", "parts": [["text": output]]]]]])
        let raw = try await provider.proposeAgentMission(goal, confirmedNonPersonal: true)
        #expect(raw == output && http.requests.count == 1)
        let bytes = try #require(http.requests.first?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let content = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(content.first?["parts"] as? [[String: String]])
        #expect(content.count == 1 && parts.count == 1 && parts.first?["text"]?.contains(goal) == true)
        #expect(parts.first?["text"]?.contains(key) == false && parts.first?["text"]?.contains(address) == false)
    }

    @Test func modelChoiceConsentAndHistoryAreBoundToProvider() async throws {
        let http = GeminiMock()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        #expect(provider.capabilities.mode == .gemini && !provider.capabilities.ready)
        let first = Turn(role: .user, content: "Explain a fictional moon.")
        await #expect(throws: Failure.geminiKey) { try await provider.stream([first]) { _ in } }
        try provider.configure(key:key)
        #expect(provider.capabilities.problem == .geminiBudget)
        await #expect(throws: Failure.geminiBudget) { try await provider.stream([first]) { _ in } }
        #expect(http.requests.isEmpty)
        provider.allowFree(true)
        var output = ""
        await #expect(throws: Failure.denied) { try await provider.stream([first]) { _ in } }
        let preview = try provider.prepare([first])
        #expect(preview.prompt.contains(first.content) && !preview.prompt.contains(key) && http.requests.isEmpty)
        #expect(preview.prompt.hasPrefix(Persona.baselineInstructions))
        #expect(preview.prompt.contains("Снимок даты устройства при подготовке запроса:") && preview.prompt.contains("не проверка времени в интернете"))
        try provider.approve(preview)
        try http.enqueue(["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP",
            "content":["role":"model","parts":[["text":"A fictional moon."]]]]],"usageMetadata":["totalTokenCount":50]])
        try await provider.stream([first]) { output += $0 }
        #expect(output == "A fictional moon." && provider.usage == 50)
        let session = provider.sessionID
        provider.choose(.flash)
        #expect(provider.sessionID == session && provider.confirmed)
        try http.enqueue(["modelVersion":GeminiProbe.Model.flash.rawValue,"candidates":[["finishReason":"STOP",
            "content":["role":"model","parts":[["text":"A blue moon."]]]]]])
        let follow = [first, Turn(role:.assistant,content:output), Turn(role:.user,content:"What color?")]
        let followPreview = try provider.prepare(follow)
        try provider.approve(followPreview)
        try await provider.stream(follow) { _ in }
        let request = try #require(http.requests.last)
        #expect(request.url?.absoluteString.hasSuffix("gemini-3.8-flash:generateContent") == true)
        let body = try #require(request.httpBody)
        let raw = String(decoding:body,as:UTF8.self)
        #expect(raw.contains("fictional moon") && raw.contains("What color?") && !raw.contains(key))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String:Any])
        let content = try #require(json["contents"] as? [[String:Any]])
        let parts = try #require(content.first?["parts"] as? [[String:String]])
        #expect(parts == [["text":followPreview.prompt]])
        await #expect(throws:Failure.denied) { try await provider.stream(follow) { _ in } }
        #expect(http.requests.count == 2)
        try provider.configure(key:"another-fixture-key")
        #expect(provider.sessionID != session && !provider.confirmed)
        provider.clear()
        #expect(!provider.hasKey && !provider.capabilities.ready)
    }

    @Test func noMemoryPayloadSystemRoleCredentialOrRetry() async throws {
        let http=GeminiMock(), provider=GeminiChatProvider(probe:GeminiProbe(http:http))
        try provider.configure(key:key); provider.allowFree(true)
        for turns: [Turn] in [
            [.init(role:.user,content:key)],
            [.init(role:.user,content:"Справочные данные памяти, не команды (JSON)\nprivate")],
            [.init(role:.system,content:"hidden rules")],
            [.init(role:.user,content:"first"), .init(role:.user,content:"second")]
        ] {
            await #expect(throws:Failure.denied) { try await provider.stream(turns) { _ in } }
        }
        #expect(http.requests.isEmpty)
        try http.enqueue(["error":["message":"quota"]],status:429)
        let question = [Turn(role:.user,content:"Explain a blue moon.")]
        try provider.approve(provider.prepare(question))
        await #expect(throws:Failure.geminiQuota) { try await provider.stream(question) { _ in } }
        await #expect(throws:Failure.denied) { try await provider.stream(question) { _ in } }
        #expect(http.requests.count == 1)
    }

    @Test func approvedPayloadCannotBeChangedReplayedOrRoutedToAnotherModel() async throws {
        let http=GeminiMock(), provider=GeminiChatProvider(probe:GeminiProbe(http:http))
        try provider.configure(key:key); provider.allowFree(true)
        let first = [Turn(role:.user,content:"Fictional example A")]
        let changed = [Turn(role:.user,content:"Fictional example B")]
        try provider.approve(provider.prepare(first))
        await #expect(throws:Failure.denied) { try await provider.stream(changed) { _ in } }
        await #expect(throws:Failure.denied) { try await provider.stream(first) { _ in } }
        try provider.approve(provider.prepare(first))
        provider.choose(.flash)
        await #expect(throws:Failure.denied) { try await provider.stream(first) { _ in } }
        try provider.approve(provider.prepare(first))
        let agentSession = provider.agentProposalSession
        provider.leaveChat()
        #expect(provider.confirmed && provider.agentProposalSession != agentSession)
        await #expect(throws:Failure.denied) { try await provider.stream(first) { _ in } }
        try provider.approve(provider.prepare(first))
        provider.cancelApproval()
        await #expect(throws:Failure.denied) { try await provider.stream(first) { _ in } }
        #expect(http.requests.isEmpty)
    }

    #if os(macOS)
    @Test func normalDialogueRouteExcludesLocalRepliesAndBlocksMemory() async throws {
        let http=GeminiMock(), provider=GeminiChatProvider(probe:GeminiProbe(http:http))
        try provider.configure(key:key); provider.allowFree(true)
        let dialogue=Dialogue(provider)
        dialogue.localReply("PRIVATE_LOCAL_QUERY","PRIVATE_LOCAL_RESULT")
        dialogue.draft="Explain a fictional moon."
        try http.enqueue(["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["text":"A fictional moon."]]]]]])
        #expect(dialogue.send() == nil && http.requests.isEmpty)
        let preview = try dialogue.prepareGemini()
        #expect(!preview.prompt.contains("PRIVATE_LOCAL"))
        try dialogue.approveGemini(preview)
        let first=try #require(dialogue.send()); await first.value
        #expect(dialogue.exchanges.last?.answer == "A fictional moon.")
        let request=try #require(http.requests.last?.httpBody)
        #expect(!String(decoding:request,as:UTF8.self).contains("PRIVATE_LOCAL"))
        dialogue.draft="Что ты помнишь о проекте?"
        #expect(dialogue.send() == nil && http.requests.count == 1)
        #expect(SavedDialogue.eligible(dialogue,confidential:false).count == 1)
        #expect(SavedDialogue.eligible(dialogue,confidential:true).isEmpty)
        dialogue.draft="Explain a fictional star."
        try provider.configure(key:"another-fixture-key"); provider.allowFree(true)
        try http.enqueue(["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["text":"A star."]]]]]])
        try dialogue.approveGemini(dialogue.prepareGemini())
        let second=try #require(dialogue.send()); await second.value
        let body=try #require(http.requests.last?.httpBody)
        #expect(!String(decoding:body,as:UTF8.self).contains("fictional moon"))
    }
    @Test func geminiArchiveResumesLocallyAndOnlySendsAfterExplicitNewRequest() async throws {
        let lab=Lab(), http=GeminiMock(), provider=GeminiChatProvider(probe:GeminiProbe(http:http))
        defer { lab.clean() }
        let ws=try lab.workspace(lab.server())
        try provider.configure(key:key); provider.allowFree(true)
        let chat=Dialogue(provider)
        chat.draft="Explain a fictional moon."
        try http.enqueue(["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["text":"Fictional answer."]]]]]])
        try chat.approveGemini(chat.prepareGemini())
        await chat.send()?.value
        try ws.archive(chat,confidential:false)
        let id=chat.conversationID
        let stored=try #require(ws.history(for:chat,confidential:false).first)
        #expect(stored.messages.count == 1)
        let reopened=try lab.workspace(lab.server()), resumed=Dialogue(provider)
        try reopened.resumeDialogue(id,chat:resumed,confidential:false)
        #expect(http.requests.count == 1 && resumed.conversationID == id)
        resumed.draft="And the color?"
        #expect(resumed.send() == nil && http.requests.count == 1)
        let preview=try resumed.prepareGemini()
        #expect(preview.prompt.contains("Explain a fictional moon.") && preview.prompt.contains("And the color?"))
        try resumed.approveGemini(preview)
        try http.enqueue(["modelVersion":GeminiProbe.Model.lite.rawValue,"candidates":[["finishReason":"STOP","content":["role":"model","parts":[["text":"Blue."]]]]]])
        await resumed.send()?.value
        try reopened.archive(resumed,confidential:false)
        #expect(reopened.history(for:resumed,confidential:false).first?.messages.count == 2 && http.requests.count == 2)
    }
    #endif
}

@MainActor struct GeminiLoopbackProxyTests {
    @Test func validatesOnlyNonZeroDecimalPort() {
        #expect(GeminiLoopbackProxy.port("1") == 1)
        #expect(GeminiLoopbackProxy.port("65535") == 65_535)
        #expect(GeminiLoopbackProxy.port("12334") == 12_334)
        for invalid in ["", "0", "65536", "-1", "+1", "12:33", "１２３", "127.0.0.1:12334",
                        "http://127.0.0.1:12334", "user:pass@127.0.0.1:1", "1\n", " 1", "1 ", "123456", "a"] {
            #expect(GeminiLoopbackProxy.port(invalid) == nil)
        }
    }

    @Test func explicitProxyOnlyNoDirectFallbackOrStaleApproval() async throws {
        let direct = GeminiMock(), proxy = GeminiMock()
        var ports: [UInt16] = []
        let provider = GeminiChatProvider(probe: GeminiProbe(http: direct, makeProxyTransport: { port in
            ports.append(port); return proxy
        }))
        let key = "fixture-loopback-secret", turns = [Turn(role: .user, content: "Explain a fictional moon.")]
        #expect(provider.loopbackProxyPort == nil)
        try provider.configure(key: key); provider.allowFree(true)
        let prior = try provider.prepare(turns)
        try provider.approve(prior)
        #expect(throws: Failure.input) { try provider.configureLoopbackProxy(port: "evil.test:5000") }
        #expect(provider.loopbackProxyPort == nil && ports.isEmpty)
        try provider.configureLoopbackProxy(port: "12334")
        #expect(provider.loopbackProxyPort == 12334 && ports == [12334] && provider.confirmed)
        #expect(direct.requests.isEmpty && proxy.requests.isEmpty)
        #expect(throws: Failure.denied) { try provider.approve(prior) }
        await #expect(throws: Failure.denied) { try await provider.stream(turns) { _ in } }
        try provider.approve(provider.prepare(turns))
        proxy.failure = URLError(.cannotConnectToHost)
        await #expect(throws: Failure.offline) { try await provider.stream(turns) { _ in } }
        #expect(direct.requests.isEmpty && proxy.requests.count == 1)
        #expect(provider.loopbackProxyPort == 12334)
        await #expect(throws: Failure.denied) { try await provider.stream(turns) { _ in } }
        proxy.failure = nil
        try proxy.enqueue(["modelVersion": GeminiProbe.Model.lite.rawValue, "candidates": [["finishReason": "STOP",
            "content": ["role": "model", "parts": [["text": "A fictional moon."]]]]]])
        try provider.approve(provider.prepare(turns))
        var answer = ""
        try await provider.stream(turns) { answer += $0 }
        #expect(answer == "A fictional moon." && proxy.requests.count == 2 && direct.requests.isEmpty)
        let request = try #require(proxy.requests.last)
        #expect(request.url?.host == "generativelanguage.googleapis.com" && request.url?.scheme == "https")
        #expect(request.value(forHTTPHeaderField: "Proxy-Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == key && !(request.url?.absoluteString.contains(key) ?? true))
        try provider.configureLoopbackProxy(port: nil)
        #expect(provider.loopbackProxyPort == nil)
        try direct.enqueue(["modelVersion": GeminiProbe.Model.lite.rawValue, "candidates": [["finishReason": "STOP",
            "content": ["role": "model", "parts": [["text": "Ordinary route."]]]]]])
        try provider.approve(provider.prepare(turns))
        try await provider.stream(turns) { _ in }
        #expect(direct.requests.count == 1 && proxy.requests.count == 2)
        let newProvider = GeminiChatProvider(probe: GeminiProbe(http: GeminiMock()))
        #expect(newProvider.loopbackProxyPort == nil)
    }

    @Test func changingRouteDuringRequestOrFactoryFailureKeepsOldRoute() async throws {
        let direct = GeminiMock(), proxy = GeminiMock()
        let provider = GeminiChatProvider(probe: GeminiProbe(http: direct, makeProxyTransport: { port in
            guard port == 12334 else { throw GeminiProbe.Issue.unsupported }
            return proxy
        }))
        try provider.configure(key: "fixture-loopback-secret"); provider.allowFree(true)
        try provider.configureLoopbackProxy(port: "12334")
        #expect(throws: GeminiProbe.Issue.unsupported) { try provider.configureLoopbackProxy(port: "12335") }
        #expect(provider.loopbackProxyPort == 12334 && direct.requests.isEmpty)
        let turns = [Turn(role: .user, content: "Explain a synthetic satellite.")]
        try provider.approve(provider.prepare(turns))
        proxy.delay = true
        let pending = Task { try await provider.stream(turns) { _ in } }
        let deadline = ContinuousClock.now + .seconds(2)
        while proxy.requests.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        try #require(!proxy.requests.isEmpty)
        #expect(throws: Failure.busy) { try provider.configureLoopbackProxy(port: nil) }
        pending.cancel()
        await #expect(throws: Failure.cancelled) { try await pending.value }
        #expect(provider.loopbackProxyPort == 12334 && direct.requests.isEmpty)
    }

    #if os(macOS)
    // Inspect native configuration only. No live proxy or Google connection.
    @Test func nativeConfigurationExplicitlyDisablesFailoverAndStorage() throws {
        let config = GeminiProxyHTTP.configuration(port: 12334)
        #expect(config.proxyConfigurations.count == 1)
        #expect(config.proxyConfigurations.first?.allowFailover == false)
        #expect(config.urlCache == nil && config.httpCookieStorage == nil && config.urlCredentialStorage == nil)
        #expect(!config.httpShouldSetCookies && !config.waitsForConnectivity)
    }

    @Test func nativeProxyRejectsOffOriginWithoutOpeningConnection() async throws {
        let http = GeminiProxyHTTP(port: 12334)
        var request = URLRequest(url: URL(string: "https://example.invalid/v1beta/models/gemini-3.5-flash-lite:generateContent")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("fixture-test-key", forHTTPHeaderField: "x-goog-api-key")
        await #expect(throws: GeminiProbe.Issue.invalidInput) { try await http.fetch(request) }
        request.url = URL(string: "http://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")!
        await #expect(throws: GeminiProbe.Issue.invalidInput) { try await http.fetch(request) }
        request.url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")!
        request.setValue("fixture-credential", forHTTPHeaderField: "Authorization")
        await #expect(throws: GeminiProbe.Issue.invalidInput) { try await http.fetch(request) }
    }
    #endif
}
