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

    @Test func serviceIntentStaysLocalAndExternalWritesAreNotLocalCommands() throws {
        let read = try #require(AgentChatCommand.parse("Проверь Gmail и предложи план"))
        #expect(read.requestedServices == ["gmail"] && read.wantsServiceRead && !read.executeRequested)
        let write = try #require(AgentChatCommand.parse("Автопилот: создай задачу в Todoist"))
        #expect(write.requestedServices == ["todoist"] && write.executeRequested && !write.explicitlyLocalWrite)
        let plan = try #require(AgentChatCommand.parse("Автопилот: проверь календарь и создай локальные задачи"))
        #expect(plan.requestedServices == ["calendar"] && plan.wantsServiceRead && plan.explicitlyLocalWrite)
    }

    @Test func combinedDayPlanRequiresExplicitNamedSourceAndReadOnlyTodayIntent() throws {
        let command = try #require(AgentChatCommand.parse("Мэйн, спланируй мой день с календарём и Todoist"))
        #expect(command.wantsDayContext && command.requestedServices == ["calendar", "todoist"])
        #expect(Conversation.blocksRemote(command.goal))
        let local = try #require(AgentChatCommand.parse("Спланируй мой день"))
        #expect(local.wantsDayContext && local.requestedServices.isEmpty)
        for text in ["Спланируй неделю с Todoist",
                     "Спланируй мой день на завтра с Todoist",
                     "Спланируй мой день и создай задачи в Todoist",
                     "Спланируй мой день, учти Gmail и Todoist",
                     "Спланируй мой день, учти память и Todoist"] {
            #expect(AgentChatCommand.parse(text)?.wantsDayContext != true)
        }
        let natural = try #require(AgentChatCommand.parse("Посмотри календарь и составь план на сегодня"))
        #expect(natural.wantsDayContext)
    }

    @Test func explicitProjectStepCompletionStaysOnMac() throws {
        let phrase = "Заверши шаг Эскиз в проекте Керамика"
        let command = try #require(AgentChatCommand.parse(phrase))
        #expect(command.wantsProjectStepCompletion && command.executeRequested)
        #expect(Conversation.blocksRemote(phrase))
        #expect(AgentChatCommand.parse("Как завершить шаг проекта?") == nil)
        #expect(AgentChatCommand.parse("Не заверши шаг Эскиз в проекте Керамика") == nil)
        #expect(AgentChatCommand.parse("Заверши задачу Эскиз", armed: true)?.wantsProjectStepCompletion == false)
    }

    @Test func armedOrdinaryConversationHasNoWriteAuthority() throws {
        let q = "Что мне лучше сделать сначала?"
        #expect(AgentChatCommand.parse(q) == nil)
        let command = try #require(AgentChatCommand.parse(q, armed: true))
        #expect(command.goal == q && !command.executeRequested)
        #expect(AgentChatCommand.isFollowup("Давай дальше"))
        #expect(AgentChatCommand.isFollowup("А что дальше?"))
        #expect(!AgentChatCommand.isFollowup("Что дальше изучать в JavaScript?"))
    }

    @Test func plainConversationAndLegacyCommandsAreNotHijacked() {
        for text in ["Как ты думаешь?", "Что такое автопилот?", "Я думаю про свой день",
                     "Покажи мои задачи", "Создай задачу купить книгу", "/агент план проекта",
                     "Открой почту", "Напиши пример: спланируй мой день"] {
            #expect(!AgentChatCommand.matches(text))
        }
    }

    @Test func cloudProposalAndImageCommandsAreReservedAndExact() {
        #expect(AgentRemoteChatCommand.matches("Облачный агент: создай задачу проверить макет"))
        #expect(AgentRemoteChatCommand.goal("Облачный агент: создай задачу проверить макет") == "создай задачу проверить макет")
        #expect(AgentRemoteChatCommand.goal("/облачный-агент token: fixture_secret_value") == nil)
        #expect(Conversation.blocksRemote("/облачный-агент token: fixture_secret_value"))
        let local = AgentImageChatCommand.parse("Создай изображение: синий стеклянный шар")
        #expect(local?.prompt == "синий стеклянный шар" && local?.cloud == false)
        let cloud = AgentImageChatCommand.parse("/изображение облако: тёмная башня")
        #expect(cloud?.prompt == "тёмная башня" && cloud?.cloud == true)
        #expect(Conversation.blocksRemote("/изображение"))
    }

    @Test func cloudCompletionRequiresOneLiteralNonpersonalTitle() {
        let goal = "Заверши задачу «Проверить макет»"
        #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + goal) == goal)
        #expect(AgentRemoteChatCommand.completionTitle(goal) == "Проверить макет")
        #expect(AgentRemoteChatCommand.completionTitle("Закрой задачу Проверить макет") == "Проверить макет")
        for value in ["Заверши задачи", "Заверши задачу #001", "Заверши задачу Эскиз; создай проект",
                      "Заверши задачу Эскиз и создай задачу Образец", "Заверши задачу «Эскиз» и закрой задачу Образец"] {
            #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + value) == nil)
        }
        #expect(AgentRemoteChatCommand.goal("/облачный-агент: Заверши задачу в Todoist") == nil)
    }

    @Test func remoteEditIntentRequiresExactQuotedNamesAndOneAction() throws {
        let cases: [(String, String, String, String)] = [
            ("Переименуй задачу «Эскиз» в «Готовый макет»", "rename_task", "Эскиз", "Готовый макет"),
            ("Добавь шаг «Эскиз» в проект «Керамика»", "add_project_step", "Керамика", "Эскиз"),
            ("Заверши шаг «Эскиз» в проекте «Керамика»", "complete_project_step", "Керамика", "Эскиз"),
            ("Отметь выполненным шаг «Эскиз» в проекте «Керамика»", "complete_project_step", "Керамика", "Эскиз")
        ]
        for (goal, tool, title, value) in cases {
            #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + goal) == goal)
            let intent = try #require(AgentRemoteChatCommand.existingIntent(goal))
            #expect(intent.tool == tool && intent.title == title && intent.value == value)
        }
        for bad in ["Переименуй задачу Эскиз в Макет", "Заверши шаг Эскиз в проекте Керамика",
                    "Переименуй задачу «Эскиз» в «Макет» и создай задачу", "Добавь шаг «Эскиз» в проект «Керамика»; удали проект",
                    "Переименуй задачу «Эскиз» в «Эскиз»", "Добавь шаг «Эскиз» в проект «Todoist»"] {
            #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + bad) == nil)
        }
    }

    @Test func malformedExplicitCommandsDoNotReachRemote() {
        for text in ["/автопилот", "/автопилот token: fixture_secret_value", "/автопилот " + String(repeating: "а", count: 1201)] {
            #expect(AgentChatCommand.matches(text))
            #expect(AgentChatCommand.parse(text) == nil)
            #expect(Conversation.blocksRemote(text))
        }
    }
    @Test func exactPriorityCommandIsLocalAndRemoteRequiresLiteralValue() throws {
        let goal = "Установи приоритет задачи «Проверить макет»: высокий"
        #expect(AgentChatCommand.matches(goal))
        #expect(AgentChatCommand.parse(goal)?.executeRequested == true)
        let intent = try #require(AgentRemoteChatCommand.priorityIntent(goal))
        #expect(intent.tool == "set_task_priority" && intent.title == "Проверить макет" && intent.value == "высокий")
        #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + goal) == goal)
        for bad in ["Установи приоритет задачи «Проверить макет»: срочный",
                    "Установи приоритет задачи Проверить макет: высокий",
                    "Установи приоритет задачи «Проверить макет»: высокий и удали проект"] {
            #expect(AgentRemoteChatCommand.matchesPriority(bad))
            #expect(AgentRemoteChatCommand.priorityIntent(bad) == nil)
            #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + bad) == nil)
        }
    }

    @Test func absoluteDeadlineCommandRequiresExactMoscowDate() throws {
        let goal = "Установи срок задачи «Проверить макет»: 21.01.2030 18:30 МСК"
        #expect(AgentChatCommand.matches(goal))
        #expect(AgentChatCommand.parse(goal)?.executeRequested == true)
        let intent = try #require(AgentRemoteChatCommand.deadlineIntent(goal))
        #expect(intent.tool == "set_task_deadline" && intent.title == "Проверить макет" && intent.value == "21.01.2030 18:30")
        #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + goal) == goal)
        for bad in ["Установи срок задачи «Проверить макет»: завтра",
                    "Установи срок задачи «Проверить макет»: 30.02.2030 12:00",
                    "Установи срок задачи «Проверить макет»: 21.01.2030 18:30 и удали проект"] {
            #expect(AgentRemoteChatCommand.matchesDeadline(bad))
            #expect(AgentRemoteChatCommand.goal("/облачный-агент: " + bad) == nil)
        }
    }

    @Test func scopedProjectReadCannotFallIntoOrdinaryRemoteChat() {
        for text in ["Покажи проект «Fixture Alpha»", "Прочитай файл «README.md» проекта «Fixture Alpha»", "/внимание"] {
            #expect(Conversation.blocksRemote(text))
        }
        #expect(!AgentChatCommand.blocksIsolatedProjectRead("Обсуждаем проект Fixture Alpha"))
    }

    @Test func naturalCreationIsNarrowAndNeverTreatsDiscussionAsAuthority() {
        #expect(AgentChatCommand.naturalCreation("Создай проект «Керамика»") == .literalProject("Создай проект «Керамика»"))
        #expect(AgentChatCommand.naturalCreation("Мэйн, пожалуйста, создай проект Керамика и разбей его на задачи") == .modelPlan("создай проект Керамика и разбей его на задачи"))
        #expect(AgentChatCommand.naturalCreation("Создай проект Керамика и добавь в него задачи") == .modelPlan("Создай проект Керамика и добавь в него задачи"))
        #expect(AgentChatCommand.naturalCreation("Создай задачи по изучению керамики") == .modelPlan("Создай задачи по изучению керамики"))
        #expect(AgentChatCommand.naturalCreation("Создай проект в GitHub") == .clarify)
        #expect(AgentChatCommand.naturalCreation("Создай проект Керамика?") == .clarify)
        #expect(AgentChatCommand.naturalCreation("Не создай проект Керамика") == nil)
        #expect(AgentChatCommand.naturalCreation("Объясни, как создать проект") == nil)
        #expect(AgentChatCommand.naturalCreation("Создай задачу купить книгу") == nil)
        #expect(AgentChatCommand.naturalCreation("Создай задачу «Проверить макет»") == .literalTask("Проверить макет"))
        #expect(AgentChatCommand.naturalCreation("Спланируй мой день и создай задачи") == nil)
        #expect(Conversation.blocksRemote("Создай проект Керамика и разбей его на задачи"))
    }

}
