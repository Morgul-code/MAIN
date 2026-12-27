import Foundation
import Testing
@testable import MainCore

@MainActor struct ModelAutoRouteHostTests {
    @Test func existingApplicationPrivacyAndCommandGatesCannotBeOverriddenByGenericTerms() {
        let localCommands = [
            "/поиск JavaScript", "/сверить проект", "Что ты помнишь о JavaScript?",
            "Добавь задачу написать алгоритм завтра", "Что сегодня в Todoist?",
            "Сохрани в память JavaScript", "Не отправляй этот SQL в облако",
            "Ты уже записал задачу про Python?", "Объясни код api_key=synthetic-secret"
        ]
        for text in localCommands {
            #expect(ModelAutoRouteHost.classify(text)?.privacy == .protected, Comment(rawValue: text))
        }
        let publicTask = ModelAutoRouteHost.classify("Спроектируй архитектуру RabbitMQ")
        #expect(publicTask?.privacy == .genericCandidate)
        #expect(publicTask?.complexity == .difficult)
    }
}
