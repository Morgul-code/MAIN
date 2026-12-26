import Foundation
import MainDomain
import Testing
@testable import MainCore

struct SimpleTaskVoiceTests {
    @Test(arguments: ["Так ну вот добавь задачу подготовить макет", "Давай создай задачу купить бумагу", "/задача сверить чертёж"])
    func exactSimpleCommandsAreLocal(_ input: String) throws {
        let draft = try #require(SimpleTaskCommand.draft(input))
        #expect(draft.isTask && draft.sensitivity == .device && draft.due == nil && draft.booking == nil)
    }

    @Test(arguments: ["Если хочешь, добавь задачу купить макет", "Добавь задачу сделать макет?", "Добавь задачу сделать макет завтра", "Добавь задачу сделать макет и удали старую", "Друг сказал добавь задачу сделать макет"])
    func uncertaintyAndCompoundTasksAreNotAutoCreated(_ input: String) {
        #expect(SimpleTaskCommand.draft(input) == nil)
    }

    @Test func voiceRateIsBoundedAndExact() {
        #expect(VoiceRateCommand.rate("Говори чуть быстрее", current: 1) == 1.1)
        #expect(VoiceRateCommand.rate("Говори помедленнее", current: 1) == 0.9)
        #expect(VoiceRateCommand.rate("Чуть побыстрее", current: 1) == 1.1)
        #expect(VoiceRateCommand.rate("Обычная скорость", current: 1.2) == 1)
        #expect(VoiceRateCommand.rate("Говори побыстрее", current: 1.4) == 1.4)
        #expect(VoiceRateCommand.rate("Говори медленнее", current: 0.6) == 0.6)
        #expect(VoiceRateCommand.rate("Почему ты говоришь быстрее?", current: 1) == nil)
    }

    @Test func chatControlsDoNotAskModelAboutApplicationState() {
        #expect(ChatHistoryCommand.match("Почему этот чат не сохраняется?") == .status)
        #expect(ChatHistoryCommand.match("Скопируй весь текущий чат") == .copy)
        #expect(ChatHistoryCommand.match("Объясни что такое чат") == nil)
        #expect(Conversation.blocksRemote("Скопируй весь текущий чат"))
    }
}
