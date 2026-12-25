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
    @Test func explicitMissingMemoryNeverBecomesAGeneratedOrArchivedClaim() async throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Семинар по физике во вторник")]).records
        let question = "Что ты помнишь о моей глиняной вазе?"
        let search = MemorySearch(http: StubHTTP())
        let missing = try #require(await search.context(question, records: rows, mode: .local, useVectors: false))
        #expect(missing == .empty)
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let chat = Dialogue(provider)
        // The predecessor actually generated a confident fictional memory.
        try http.localCatalog()
        http.linesToSend = [#"{"message":{"content":"У тебя красная ваза."},"done":true,"done_reason":"stop"}"#]
        chat.draft = question
        let task = chat.send(personal: missing)
        await task?.value
        #expect(task == nil && http.sent.count == 1)
        #expect(chat.exchanges.last?.answer.contains("не означает, что записи нет") == true)
        #expect(chat.exchanges.last?.localOperation == true && chat.exchanges.last?.receipt == nil)
        #expect(chat.exchanges.last?.sources.isEmpty == true && chat.exchanges.last?.contextCount == 0)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        // No workspace or approved records is indistinguishable from no hit.
        chat.draft = "Что записано в памяти о моем маршруте?"
        let second = chat.send()
        await second?.value
        #expect(second == nil && http.sent.count == 1)
        #expect(chat.exchanges.last?.localOperation == true)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
    }
    @Test func explicitRecallIsNarrowAndPositiveEvidenceStillReachesProvider() async throws {
        for question in ["Что ты помнишь о семинаре?", "Что записано в памяти об Орионе", "Что ты помнишь обо мне?"] {
            #expect(PersonalContext.explicitRecall(question))
        }
        let ordinary = ["Как мне подготовиться к семинару?", "Что ты помнишь о семинаре и как мне подготовиться?",
                        "Что ты помнишь о семинаре, посоветуй книгу.",
                        "Если я спрошу что ты помнишь о семинаре?",
                        "«Что ты помнишь о семинаре?»",
                        "Переведи: что записано в памяти о семинаре?",
                        "Что ты помнишь о семинаре? Напиши письмо",
                        "Что ты помнишь о семинаре\nпомоги"]
        for question in ordinary { #expect(!PersonalContext.explicitRecall(question), "\(question)") }
        let rows = try Examples().snapshot([Draft("Семинар по физике во вторник")]).records
        let question = "Что ты помнишь о семинаре?"
        let search = MemorySearch(http: StubHTTP())
        let positive = try #require(await search.context(question, records: rows, mode: .local, useVectors: false))
        #expect(positive.ids == [rows[0].id])
        let http = StubHTTP()
        try http.localCatalog()
        let provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try await provider.check()
        let chat = Dialogue(provider)
        try http.localCatalog()
        http.linesToSend = [#"{"message":{"content":"Семинар во вторник."},"done":true,"done_reason":"stop"}"#]
        chat.draft = question
        await chat.send(personal: positive)?.value
        #expect(chat.exchanges.last?.state == .complete && chat.exchanges.last?.localOperation == false)
        #expect(chat.exchanges.last?.sources.map(\.id) == [rows[0].id])
        #expect(http.sent.count == 3)
        var blocked = rows
        blocked[0].clearRestoredPermissions()
        let denied = try #require(await search.context(question, records: blocked, mode: .local, useVectors: false))
        #expect(denied == .empty)
        chat.draft = question
        #expect(chat.send(personal: denied) == nil && http.sent.count == 3)
        #expect(chat.exchanges.last?.answer == PersonalContext.unconfirmedRecall)
        #expect(chat.exchanges.last?.sources.isEmpty == true)
        try http.localCatalog()
        http.linesToSend = [#"{"message":{"content":"Повтори материал."},"done":true,"done_reason":"stop"}"#]
        chat.draft = ordinary[0]
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .complete && chat.exchanges.last?.localOperation == false)
        #expect(http.sent.count == 5)
        let request = try #require(http.sent.last?.httpBody)
        let json = String(decoding: request, as: UTF8.self)
        #expect(!json.contains(PersonalContext.unconfirmedRecall) && !json.contains(question))
        #expect(SavedDialogue.eligible(chat, confidential: false).map(\.question) == [ordinary[0]])
    }

    @Test func explicitBrowseNeverReachesProviderOrSavedHistory() async throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Учебный проект называется Меридиан.")]).records
        let question="/поиск учебный проект"
        #expect(PersonalContext.retrieve(question,records:rows,mode:.local,now:f.now) == .empty)
        let candidate=PersonalContext.candidateReply("учебный проект",records:rows,mode:.local,now:f.now)
        #expect(candidate.sources.map(\.id)==[rows[0].id])
        let http=StubHTTP(); try http.localCatalog()
        let provider=LocalProvider(endpoint:LocalProvider.origin,http:http);try await provider.check()
        let chat=Dialogue(provider)
        chat.localReply(question,candidate.answer,sources:candidate.sources)
        #expect(chat.exchanges.last?.localOperation==true && chat.exchanges.last?.contextCount==1)
        #expect(SavedDialogue.eligible(chat,confidential:false).isEmpty)
        // Bypass normal UI dispatch as an adversarial test. Even a supplied
        // confirmed evidence payload cannot turn a read-only browse into chat.
        let ordinary=PersonalContext.retrieve("Учебный проект Меридиан",records:rows,mode:.local,now:f.now)
        #expect(!ordinary.ids.isEmpty)
        chat.draft=question
        #expect(chat.send(personal:ordinary)==nil && http.sent.count==1)
        #expect(chat.exchanges.last?.localOperation==true)
        try http.localCatalog()
        http.linesToSend=[#"{"message":{"content":"Обычный ответ."},"done":true,"done_reason":"stop"}"#]
        chat.draft="Расскажи анекдот"
        await chat.send()?.value
        let request=try #require(http.sent.last?.httpBody)
        let json=String(decoding:request,as:UTF8.self)
        #expect(!json.contains("Меридиан") && !json.contains(question))
        #expect(SavedDialogue.eligible(chat,confidential:false).map(\.question)==["Расскажи анекдот"])
    }

}
