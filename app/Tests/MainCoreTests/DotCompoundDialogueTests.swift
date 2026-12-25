import MainDomain
import Testing
@testable import MainCore

@MainActor struct DotCompoundDialogueTests {
    @Test func overloadedMemoryQuestionNeverReachesGenerator() async throws {
        let f = Examples()
        let rows = try f.snapshot([
            Draft("Кларнет лежит в футляре"),
            Draft("Скрипка находится на полке"),
            Draft("Рожок в шкафу"),
            Draft("Ноутбук заряжается на столе"),
            Draft("Тромбон лежит в кладовке")
        ]).records
        let question = "Где кларнет и где скрипка и где рожок и где ноутбук и где тромбон?"
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let dialogue = Dialogue(provider)
        dialogue.draft = question
        let context = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(dialogue.send(personal: context) == nil)
        #expect(http.sent.count == 1) // readiness request only; never /api/chat
        #expect(dialogue.exchanges.last?.answer.contains("Разделите") == true)
        #expect(dialogue.exchanges.last?.localOperation == true)
        #expect(dialogue.exchanges.last?.receipt == nil)
        #expect(dialogue.exchanges.last?.contextCount == 0)
    }
    @Test func oversizedEvidenceNeverReachesGeneratorAsAPrefix() async throws {
        let f = Examples()
        let prefix = String(repeating: "На черновой странице записаны вымышленные заметки. ", count: 8)
        let rows = try f.snapshot([Draft(prefix + "Семинар по физике во вторник.")]).records
        let question = "Когда семинар по физике?"
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let dialogue = Dialogue(provider)
        dialogue.draft = question
        let context = PersonalContext.retrieve(question, records: rows, mode: .local, now: f.now)
        #expect(dialogue.send(personal: context) == nil)
        #expect(http.sent.count == 1)
        #expect(dialogue.exchanges.last?.answer.contains("не запрошен") == true)
        #expect(dialogue.exchanges.last?.contextCount == 0)
        #expect(dialogue.exchanges.last?.localOperation == true)
        #expect(dialogue.exchanges.last?.receipt == nil)
    }
}
