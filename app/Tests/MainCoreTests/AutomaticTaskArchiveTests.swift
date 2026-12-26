import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct AutomaticTaskArchiveTests {
    @Test func datedExplicitTaskPersistsLocallyWithDeadlineAndNoBooking() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let iso = ISO8601DateFormatter(), now = try #require(iso.date(from: "2026-12-26T10:15:00Z"))
        let source = "Ладно сохрани задачу сегодня нужно будет проверить эскиз перед встречей"
        let created = try ws.autoCreateSimpleTask(source, confidential: false, now: now)
        let receipt = try #require(created)
        let saved = try #require(ws.record(receipt.target)?.current)
        #expect(saved.isTask && saved.text == "проверить эскиз перед встречей")
        #expect(saved.due == iso.date(from: "2026-12-26T20:59:00Z") && saved.booking == nil)
        #expect(saved.sensitivity == .device && receipt.delivery == .device && ws.queue.isEmpty)
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.record(receipt.target)?.current == saved)
        #expect(try reopened.autoCreateSimpleTask("Создай задачу проверить другой эскиз завтра", confidential: true, now: now) == nil)
        #expect(try reopened.autoCreateSimpleTask("Добавь задачу в Todoist: проверить следующий эскиз", confidential: false, now: now) == nil)
        try reopened.setAutoCreateSimpleTasks(false)
        #expect(try reopened.autoCreateSimpleTask("Создай задачу проверить следующий эскиз завтра", confidential: false, now: now) == nil)
        #expect(reopened.records.count == 1)
    }

    @Test func taskReceiptPersistsAsDisplayOnlyChatHistory() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let source = "Так ну вот добавь задачу подготовить макет"
        let created = try ws.autoCreateSimpleTask(source, confidential: false)
        let receipt = try #require(created)
        #expect(receipt.delivery == .device && ws.queue.isEmpty && ws.records.count == 1)
        #expect(ws.record(receipt.target)?.current?.text == "подготовить макет")
        let http = StubHTTP(), provider = LocalProvider(endpoint: LocalProvider.origin, http: http)
        try http.localCatalog()
        try await provider.check()
        let chat = Dialogue(provider)
        chat.localReply(source, "Сохранено только на Mac · подготовить макет.", receipt: receipt)
        try ws.autoArchive(chat, confidential: false)
        let saved = try #require(ws.history(for: chat, confidential: false).first)
        #expect(saved.messages.first?.localOnly == true && SavedDialogue.eligible(chat, confidential: false).isEmpty)
        let reopened = try lab.workspace(lab.server())
        try reopened.resumeDialogue(saved.id, chat: chat, confidential: false)
        #expect(chat.exchanges.first?.archivedLocalOnly == true && chat.exchanges.first?.receipt == nil)
        #expect(chat.transcript.contains("подготовить макет") && chat.ordinaryContext().isEmpty)
        #expect(SavedDialogue.stored(chat, confidential: false).first?.localOnly == true)
        #expect(throws: DomainError.duplicate) { try reopened.autoCreateSimpleTask(source, confidential: false) }
        try reopened.setAutoCreateSimpleTasks(false)
        #expect(try reopened.autoCreateSimpleTask("Добавь задачу купить бумагу", confidential: false) == nil)
    }
}
