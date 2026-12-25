import Foundation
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
        let search = MemorySearch(http: StubHTTP())
        let context = try #require(await search.context(question, records: rows, mode: .local, useVectors: false))
        #expect(dialogue.send(personal: context) == nil)
        #expect(http.sent.count == 1)
        #expect(dialogue.exchanges.last?.searchCoverage == .lexical)
        #expect(dialogue.exchanges.last?.answer.contains("не запрошен") == true)
        #expect(context.ids.isEmpty && context.payload.isEmpty)
        #expect(dialogue.exchanges.last?.contextCount == 1)
        #expect(dialogue.exchanges.last?.sources.map(\.id) == [rows[0].id])
        #expect(dialogue.exchanges.last?.localOperation == true)
        #expect(dialogue.exchanges.last?.receipt == nil)
    }
    @Test func coverageStaysLocalWithoutContaminatingOtherTurnsOrArchive() async throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Семинар по физике во вторник")]).records
        let question = "Когда семинар?"
        let search = MemorySearch(http: StubHTTP())
        let context = try #require(await search.context(question, records: rows, mode: .local, useVectors: false))
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let chat = Dialogue(provider)
        try http.localCatalog()
        http.linesToSend = [#"{"message":{"content":"Во вторник."},"done":true,"done_reason":"stop"}"#]
        chat.draft = question
        await chat.send(personal: context)?.value
        #expect(chat.exchanges.last?.state == .complete)
        #expect(chat.exchanges.last?.searchCoverage == .lexical)
        let body = try #require(http.sent.last?.httpBody)
        let json = String(decoding: body, as: UTF8.self)
        #expect(json.contains("Семинар по физике") && !json.contains("Память: только") && !json.contains("Смысловой поиск не применялся"))
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        try http.localCatalog()
        http.linesToSend = [#"{"message":{"content":"Независимый ответ."},"done":true,"done_reason":"stop"}"#]
        chat.draft = "Что такое квазары?"
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .complete && chat.exchanges.last?.searchCoverage == nil)
        let nextBody = try #require(http.sent.last?.httpBody)
        #expect(!String(decoding: nextBody, as: UTF8.self).contains(question))
        #expect(SavedDialogue.eligible(chat, confidential: false).map(\.question) == ["Что такое квазары?"])
        chat.invalidatePersonalContext()
        #expect(chat.exchanges.count == 1 && chat.exchanges.first?.searchCoverage == nil)
    }
}
