import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class ContinuityHTTP: Transport {
    var requests: [URLRequest] = []
    var text = "Синтетический ответ."
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        return Reply(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "modelVersion": GeminiProbe.Model.lite.rawValue,
            "candidates": [["finishReason": "STOP", "content": ["role": "model", "parts": [["text": text]]]]]
        ]))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw Failure.denied
    }
}

@MainActor struct ChatContinuityTests {
    private func send(_ question: String, _ chat: Dialogue) async throws {
        chat.draft = question
        let prepared = try chat.prepareGemini()
        try chat.approveGemini(prepared)
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .complete)
    }

    @Test func longGeminiChatKeepsOrdinaryTurnsAcrossLocalReplies() async throws {
        let http = ContinuityHTTP(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        try provider.configure(key: "synthetic-credential")
        provider.allowFree(true)
        let chat = Dialogue(provider)
        let anchor = "В вымышленном проекте я собираюсь сделать макет маяка."
        try await send(anchor, chat)
        for i in 0..<20 {
            chat.localReply("Локальная команда номер \(i)", "PRIVATE_MARKER \(i)")
            try await send("Синтетический вопрос \(i)", chat)
        }
        chat.draft = "Что я собираюсь сделать?"
        let prepared = try chat.prepareGemini()
        #expect(prepared.prompt.contains(anchor))
        #expect(!prepared.prompt.contains("PRIVATE_MARKER") && !prepared.prompt.contains("Локальная команда"))
        #expect(prepared.prompt.contains("Синтетический вопрос 0"))
        #expect(prepared.prompt.utf8.count <= 32_000)
        #expect(chat.transcript.contains(anchor) && chat.transcript.contains("MAIN (на Mac):") &&
                chat.transcript.contains("Модель (") && chat.transcript.contains("PRIVATE_MARKER"))
        try provider.configure(key: "different-fixture-credential")
        provider.allowFree(true)
        chat.draft = "Новая регистрация"
        #expect(!(try chat.prepareGemini()).prompt.contains(anchor))
    }

    @Test func falseShortReceiptCannotReplayOrArchive() async throws {
        let http = ContinuityHTTP(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        try provider.configure(key: "synthetic-credential")
        provider.allowFree(true)
        let chat = Dialogue(provider)
        http.text = "Записал: вымышленный проект."
        try await send("Синтетическая фраза", chat)
        #expect(chat.exchanges.last?.withheld == true && chat.exchanges.last?.receipt == nil)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        #expect(chat.ordinaryContext().isEmpty)
    }

    @Test func exportLabelsOwnerModelAndLocalReplyInOrder() async throws {
        let http = ContinuityHTTP(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        try provider.configure(key: "synthetic-credential")
        provider.allowFree(true)
        let chat = Dialogue(provider)
        http.text = "Ответ на первое сообщение."
        try await send("Первая реплика", chat)
        chat.localReply("Вторая реплика", "Локальная сводка.")
        chat.draft = "Неотправленный черновик"
        let exported = chat.transcript
        #expect(exported.hasPrefix("Я:\nПервая реплика\n\nМодель ("))
        #expect(exported.contains("Ответ на первое сообщение.\n\n──────────\n\nЯ:\nВторая реплика\n\nMAIN (на Mac):\nЛокальная сводка."))
        #expect(!exported.contains("Неотправленный черновик"))
    }

    @Test func olderRelevantOrdinaryTurnReturnsWithoutLocalResults() async throws {
        let http = ContinuityHTTP(), provider = GeminiChatProvider(probe: GeminiProbe(http: http))
        try provider.configure(key: "synthetic-credential")
        provider.allowFree(true)
        let chat = Dialogue(provider)
        let anchor = "В вымышленном проекте макет маяка будет деревянным."
        try await send(anchor, chat)
        chat.localReply("Локальная заметка о маяке", "UNSHARED_LOCAL_MARKER")
        for i in 0..<29 { try await send("Синтетическая реплика номер \(i)", chat) }
        chat.draft = "Напомни, что решили про макет маяка?"
        let prepared = try chat.prepareGemini()
        #expect(prepared.prompt.contains(anchor))
        #expect(prepared.prompt.contains("Синтетическая реплика номер 28"))
        #expect(!prepared.prompt.contains("UNSHARED_LOCAL_MARKER"))
        #expect(chat.ordinaryContext().count <= 48 && prepared.prompt.utf8.count <= 32_000)
        chat.draft = "Как дела?"
        #expect(!(try chat.prepareGemini()).prompt.contains(anchor))
    }
}
