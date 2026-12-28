import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class TitleFixtureProvider: AIProvider {
    var fail = false
    var requests = 0
    var capabilities: Capabilities { .init(mode: .local, model: "Synthetic title test", problem: nil) }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests += 1
        if fail { throw Failure.offline }
        emit("Синтетический ответ.")
    }
}

@MainActor struct ChatTitleTests {
    @Test func extractsConciseTopicWithoutModelOrRawURLs() {
        #expect(ChatTitle.summarize("Так, объясни мне замыкания в JavaScript на простом примере") == "Замыкания в JavaScript")
        #expect(ChatTitle.summarize("Слушай, можешь объяснить Promise.all?") == "Promise.all")
        #expect(ChatTitle.summarize("Составь план дня\nс учётом дедлайнов и времени") == "План дня с учётом дедлайнов и времени")
        #expect(ChatTitle.summarize("Explain iPhone battery health with a simple example") == "iPhone battery health")
        #expect(ChatTitle.summarize("Покажи содержимое ссылки https://example.test/a?token=hidden-value")
            == "Содержимое ссылки")
        #expect(ChatTitle.summarize("password: synthetic-secret") == ChatTitle.fallback)
        #expect(ChatTitle.summarize("  \n   ") == ChatTitle.fallback)
        let long = ChatTitle.summarize("Объясни " + String(repeating: "длинная тема ", count: 40))
        #expect(long.count <= 56 && !long.contains(where: \.isNewline))
        #expect(long.split(separator: " ").count <= 7 && !long.hasSuffix(" "))
    }

    @Test func titleOnlyAfterCompletedRequestAndNeverFromFailedDraftOrProtectedReceipt() async throws {
        let provider = TitleFixtureProvider(), chat = Dialogue(provider)
        #expect(chat.automaticTitle == nil)
        chat.draft = "Черновой текст"
        #expect(chat.automaticTitle == nil)
        provider.fail = true
        await chat.send()?.value
        #expect(chat.automaticTitle == nil)
        chat.localReply("Локальная личная операция", "Защищённый результат")
        #expect(chat.automaticTitle == nil)
        provider.fail = false
        chat.draft = "Объясни замыкания в JavaScript на простом примере"
        await chat.send()?.value
        #expect(chat.automaticTitle == "Замыкания в JavaScript")
        chat.draft = "Обсудим совсем другую тему"
        await chat.send()?.value
        #expect(chat.automaticTitle == "Замыкания в JavaScript")
        let archived = try SavedDialogue(dialogue: chat, confidential: false, now: Date())
        #expect(archived.displayTitle == "Замыкания в JavaScript")
        #expect(provider.requests == 3)
    }

    @Test func draftTemporaryNavigationDoesNotFreezePlaceholderOrRenameOtherChat() async throws {
        let provider = TitleFixtureProvider(), chat = Dialogue(provider), profile = UUID(), now = Date()
        chat.draft = "Объясни замыкания в JavaScript на простом примере"
        let first = chat.conversationID
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.startNextChat()
        let second = chat.conversationID
        chat.draft = "Составь план дня"
        await chat.send()?.value
        #expect(chat.automaticTitle == "План дня")
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now.addingTimeInterval(1)).retained)
        #expect(chat.resumeTemporary(first, profile: profile, confidential: false, now: now.addingTimeInterval(2)))
        #expect(chat.automaticTitle == nil)
        await chat.send()?.value
        #expect(chat.automaticTitle == "Замыкания в JavaScript")
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now.addingTimeInterval(3)).retained)
        #expect(chat.resumeTemporary(second, profile: profile, confidential: false, now: now.addingTimeInterval(4)))
        #expect(chat.automaticTitle == "План дня")
        #expect(provider.requests == 2)
    }

    @Test func archivePersistsTitleAfterRestartAndManualRenameWins() async throws {
        let lab = Lab(), provider = TitleFixtureProvider()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let chat = Dialogue(provider)
        chat.draft = "Объясни замыкания в JavaScript на простом примере"
        await chat.send()?.value
        try ws.archive(chat, confidential: false)
        let id = chat.conversationID
        #expect(ws.history(for: chat, confidential: false).first?.displayTitle == "Замыкания в JavaScript")
        try ws.renameDialogue(id, name: "Личное название", chat: chat, confidential: false)
        let reopened = try lab.workspace(lab.server())
        let resumed = Dialogue(provider)
        try reopened.resumeDialogue(id, chat: resumed, confidential: false)
        #expect(resumed.automaticTitle == "Личное название")
        resumed.draft = "Составь план дня"
        await resumed.send()?.value
        try reopened.archive(resumed, confidential: false)
        #expect(reopened.history(for: resumed, confidential: false).first?.displayTitle == "Личное название")
        resumed.startNextChat()
        #expect(resumed.automaticTitle == nil && resumed.conversationID != id)
        #expect(provider.requests == 2)
    }
}
