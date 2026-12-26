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

    @Test(arguments: ["Если хочешь, добавь задачу купить макет", "Добавь задачу сделать макет?", "Добавь задачу сделать макет и удали старую", "Друг сказал добавь задачу сделать макет"])
    func uncertaintyAndCompoundTasksAreNotAutoCreated(_ input: String) {
        #expect(SimpleTaskCommand.matches(input))
        #expect(SimpleTaskCommand.draft(input) == nil)
    }

    @Test func naturalOwnerTaskUsesStatedDayAndPreservesTitleWithoutBooking() throws {
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2026-12-26T10:15:00Z"))
        let command = "Ладно короче сохрани задачу сегодня нужно будет по чертежам ну несколько эскизов проверить перед встречей с командой"
        let draft = try #require(SimpleTaskCommand.draft(command, now: now))
        #expect(draft.text == "по чертежам несколько эскизов проверить перед встречей с командой")
        #expect(draft.isTask && draft.sensitivity == .device && draft.booking == nil)
        #expect(draft.observed == now && draft.due == iso.date(from: "2026-12-26T20:59:00Z"))
        #expect(SimpleTaskCommand.matches(command) && Conversation.blocksRemote(command))
    }

    @Test func explicitRelativeAndAbsoluteDeadlinesUseMoscowTime() throws {
        let iso = ISO8601DateFormatter(), now = try #require(iso.date(from: "2026-12-26T10:15:00Z"))
        let fixtures: [(String, String, String)] = [
            ("Добавь задачу сделать макет завтра", "сделать макет", "2026-12-27T20:59:00Z"),
            ("Сохрани задачу на сегодня: проверить чертёж", "проверить чертёж", "2026-12-26T20:59:00Z"),
            ("Добавь на завтра задачу купить бумагу", "купить бумагу", "2026-12-27T20:59:00Z"),
            ("Создай задачу Проверить макет до завтра в 17:00", "Проверить макет", "2026-12-27T14:00:00Z"),
            ("Создай задачу сверить отчёт к 31.12.2026 в 08:15", "сверить отчёт", "2026-12-31T05:15:00Z"),
            ("Добавь задачу 2027-01-03 проверить чертёж", "проверить чертёж", "2027-01-03T20:59:00Z"),
            ("Сохрани мне задачу завтра до 17:30: проверить макет", "проверить макет", "2026-12-27T14:30:00Z")
        ]
        for (command, title, expected) in fixtures {
            let draft = try #require(SimpleTaskCommand.draft(command, now: now), Comment(rawValue: command))
            #expect(draft.text == title && draft.due == iso.date(from: expected) && draft.booking == nil)
        }
    }

    @Test(arguments: [
        "Ладно сохрани задачу",
        "Добавь задачу сегодня сделать макет завтра",
        "Добавь задачу сделать макет на понедельник",
        "Сохрани задачу завтра в 14:30 проверить макет",
        "Добавь задачу до 25:99 проверить чертёж",
        "Создай задачу проверить чертёж до 2027-02-31",
        "Сохрани задачу проверить чертёж до 30 декабря",
        "Добавь задачу завтра проверить чертёж на 40 минут",
        "Пожалуйста добавь задачи: проверить макет, купить бумагу",
        "Друг сказал добавь задачу купить бумагу",
        "Не добавь задачу проверить макет",
        "Если хочешь, сохрани задачу проверить чертёж",
        "Сохрани задачу пароль synthetic-secret",
        "Добавь задачу в Todoist: Проверить макет",
        "Сохрани задачу в Todoist: Проверить макет",
        "Сохрани задачу в календарь: проверить чертёж"
    ])
    func uncertainOrExternalAttemptIsReservedButNotAutoCreated(_ input: String) {
        #expect(SimpleTaskCommand.matches(input))
        #expect(SimpleTaskCommand.draft(input) == nil)
        #expect(Conversation.blocksRemote(input))
    }

    @Test func taskDiscussionAndExistingNonTaskReadAreNotExplicitCreation() {
        #expect(!SimpleTaskCommand.matches("Какие у меня задачи на сегодня?"))
        #expect(!SimpleTaskCommand.matches("Сколько времени нужно на подготовку макета"))
        #expect(!SimpleTaskCommand.matches("Объясни что такое задача"))
        #expect(TodoistCommand.matches("Добавь задачу в Todoist: проверить макет"))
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
