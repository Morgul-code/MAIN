import Foundation
import Testing
@testable import MainCore

struct AgentChatCommandTests {
    @Test func explicitAndNaturalRequestsStayOnMac() {
        for text in ["/автопилот проверь задачи", "Автопилот: создай задачу купить книгу",
                     "Мэйн, спланируй мой день", "посмотри мои задачи и составь план на завтра",
                     "Используй мою память и предложи план"] {
            #expect(AgentChatCommand.matches(text))
            #expect(AgentChatCommand.parse(text) != nil)
            #expect(Conversation.blocksRemote(text))
        }
        #expect(AgentChatCommand.parse("Автопилот: создай задачу купить книгу")?.executeRequested == true)
        #expect(AgentChatCommand.parse("Спланируй мой день")?.executeRequested == false)
    }

    @Test func plainConversationAndLegacyCommandsAreNotHijacked() {
        for text in ["Как ты думаешь?", "Что такое автопилот?", "Я думаю про свой день",
                     "Покажи мои задачи", "Создай задачу купить книгу", "/агент план проекта",
                     "Открой почту", "Напиши пример: спланируй мой день"] {
            #expect(!AgentChatCommand.matches(text))
        }
    }

    @Test func malformedExplicitCommandsDoNotReachRemote() {
        for text in ["/автопилот", "/автопилот token: fixture_secret_value", "/автопилот " + String(repeating: "а", count: 1201)] {
            #expect(AgentChatCommand.matches(text))
            #expect(AgentChatCommand.parse(text) == nil)
            #expect(Conversation.blocksRemote(text))
        }
    }
}
