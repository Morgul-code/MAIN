import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct Audit32PrivacyTests {
    private let controls = [
        "Только на этом Mac. Я предпочитаю короткие прогулки",
        "Только на моём устройстве, я обычно гуляю один",
        "Без облака, я люблю тишину",
        "Я люблю тишину, не отправляй эту фразу в OpenAI",
        "Не передавайте мои слова модели",
        "Не надо пересылать это в ChatGPT",
        "Я предпочитаю тишину, не  запоминай это",
        "Мне нужно разобрать архив, НЕ\nСОХРАНЯЙ это",
        "Не добавляй это в память, я люблю тишину",
        "Отмена!", "Отмени отправку", "Я передумала", "Не надо", "Стоп, я передумал",
        "Хватит, сделаем паузу."
    ]
    private let commands = [
        "/запомни Я люблю рисовать",
        "/задача Я обычно сверяю список",
        "Запиши задачу: Я обычно сверяю список",
        "Переименуй задачу Черновик в Я люблю рисовать",
        "Закрой задачу Я люблю рисовать"
    ]

    @Test func controlsStayLocalWithOrWithoutPendingQuestion() {
        for text in controls {
            for pending in [false, true] {
                var c = Conversation()
                if pending { _ = c.interpret("Мне нужно прочитать статью", records: []) }
                guard case .reply = c.interpret(text, records: []) else {
                    Issue.record("Expected local reply for \(text)")
                    continue
                }
                #expect(c.follow == nil)
            }
        }
        #expect(!Conversation.blocksRemote("Когда будет пауза между занятиями?"))
        #expect(!CandidateReader.permissible("Ты уже записал, что я люблю рисовать"))
        #expect(CandidateReader.likely("Обычно я читаю на кухне"))
        #expect(CandidateReader.likely("Надо бы проверить схему проекта"))
    }

    @Test func explicitCommandsStillUseTheLocalParser() {
        for (index, text) in commands.enumerated() {
            var c = Conversation()
            switch c.interpret(text, records: []) {
            case .propose(let op):
                #expect(index < 3 && op.origin == .dialogue)
            case .reply:
                #expect(index >= 3)
            case .chat:
                Issue.record("Command fell through to chat \(text)")
            }
        }
    }

    @Test func noRequestOrReplayThroughEitherCloudPath() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let chat = Dialogue(plan)
        for text in controls + commands {
            #expect(Conversation.blocksRemote(text), "\(text)")
            #expect(!CandidateReader.likely(text) && !CandidateReader.permissible(text), "\(text)")
            await #expect(throws: DomainError.forbidden) {
                try await CandidateReader.propose(text, using: plan, confidential: false)
            }
            chat.draft = text
            #expect(chat.send() == nil)
            #expect(chat.exchanges.last?.localOperation == true)
        }
        #expect(http.sent.count == 1)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        http.linesToSend = [#"data: {"type":"response.output_text.delta","delta":"Ответ"}"#,
                            #"data: {"type":"response.completed"}"#]
        chat.draft = "Почему небо голубое?"
        await chat.send()?.value
        let body = try #require(http.sent.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let turns = try #require(json["input"] as? [[String: String]])
        #expect(turns.map { $0["content"] } == ["Почему небо голубое?"])
        #expect(SavedDialogue.eligible(chat, confidential: false).map(\.question) == ["Почему небо голубое?"])
    }

    @Test func cancellationAndReauthorizationBeforeDispatch() async throws {
        let http = StubHTTP(), plan = PlanProvider(vault: MemoryVault.signedIn(), http: http)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let text = "Мне нравится рисовать"
        let extraction = Task { @MainActor in
            try await CandidateReader.propose(text, using: plan, confidential: false)
        }
        extraction.cancel()
        await #expect(throws: CancellationError.self) { try await extraction.value }
        let chat = Dialogue(plan)
        chat.draft = "Что такое перспектива?"
        let pending = try #require(chat.send())
        let previous = plan.sessionID
        try plan.select(0)
        #expect(plan.sessionID != previous)
        await pending.value
        #expect(http.sent.count == 1)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
    }
}
