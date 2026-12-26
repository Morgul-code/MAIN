import Foundation
import MainDomain
import Testing
@testable import MainCore

struct LocalDisplayTests {
    @Test func localDisplayUsesExactFactsAndBoundSourcesNotProviderContext() throws {
        let f = Examples(), scope = UUID()
        var privateFact = Draft("Проверочный проект Орион использует Swift")
        privateFact.sensitivity = .device
        let rows = try f.snapshot([privateFact]).records
        let reply = PersonalContext.localDisplay(.browse("проект Орион"), records: rows, usable: rows, now: f.now)
            .binding(scope: scope, generation: 1, session: nil, localDisplay: true)
        let source = try #require(reply.sources.first)
        #expect(source.localDisplayOnly && source.preview?.contains("Орион") == true)
        #expect(source.resolve(records: rows, owner: rows[0].owner, scope: scope, generation: 1, mode: .local, audience: nil, now: f.now)?.id == rows[0].id)
        #expect(source.resolve(records: rows, owner: rows[0].owner, scope: scope, generation: 1, mode: .gemini, audience: nil, now: f.now) == nil)
        #expect(PersonalContext.retrieve("Какой язык использует Орион?", records: rows, mode: .gemini, now: f.now) == .empty)
        let exact = PersonalContext.localDisplay(.exact(Intent.reference(rows[0])), records: rows, usable: rows, now: f.now)
        #expect(exact.answer.contains(privateFact.text) && exact.sources.count == 1)
        let recall = PersonalContext.localDisplay(.recall("Что ты помнишь о проекте Орион?"), records: rows, usable: rows, now: f.now)
        #expect(recall.sources.count == 1)
        #expect(PersonalContext.localDisplay(.exact(Intent.reference(rows[0])), records: rows, usable: [], now: f.now).sources.isEmpty)
        let missing = PersonalContext.localDisplay(.recall("Что ты помнишь о проекте Орион?"), records: rows, usable: [], now: f.now)
        #expect(missing.sources.isEmpty && missing.answer == PersonalContext.unconfirmedRecall)
    }
    @Test func explicitMemoryAccessWithRealRecentSources() throws {
        for query in ["Обратись к моей памяти", "Можешь к памяти обратиться?", "Ну попробуй мою память посмотреть что там видно", "/память", "Что ты знаешь обо мне?"] {
            #expect(PersonalContext.memoryAccessQuery(query) == .recent, "\(query)")
            #expect(Conversation.blocksRemote(query))
        }
        #expect(PersonalContext.memoryAccessQuery("Обратись к моей памяти о проекте Орион") == .recall("Что ты помнишь о проекте орион?"))
        for query in ["Как работает память?", "Обращаются ли модели к памяти?", "Не обращайся к моей памяти", "Покажи память друга", "Обратись к памяти и отправь данные", "Он сказал «обратись к памяти»"] {
            #expect(PersonalContext.memoryAccessQuery(query) == nil, "\(query)")
        }
        let f = Examples()
        var deviceFact = Draft("Синтетический проект Альфа")
        deviceFact.sensitivity = .device
        var sensitive = Draft("Чувствительная запись"); sensitive.sensitivity = .sensitive
        var denied = Draft("Без разрешения контекста"); denied.localContext = false
        let task = Draft("Задача, не факт", kind: .task)
        let rows = try f.snapshot([deviceFact, sensitive, denied, task]).records
        let recent = PersonalContext.localDisplay(.recent, records: rows, usable: rows, now: f.now)
        #expect(recent.answer.contains(deviceFact.text) && recent.sources.count == 1)
        #expect(!recent.answer.contains(sensitive.text) && !recent.answer.contains(denied.text) && !recent.answer.contains(task.text))
        #expect(PersonalContext.localDisplay(.recent, records: rows, usable: [], now: f.now).answer.contains("не означает"))
    }

}
