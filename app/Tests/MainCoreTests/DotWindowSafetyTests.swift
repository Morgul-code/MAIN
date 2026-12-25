import Foundation
import MainDomain
import Testing
@testable import MainCore

struct DotWindowSafetyTests {
    private func answer(_ text: String, records: [Record], now: Date) throws -> String {
        guard case .reply(let body)? = Conversation.checkWindow(text, records: records, now: now)
        else { throw DomainError.invalid }
        return body
    }

    @Test func windowRespectsReturnTravelAfterCompletedTask() throws {
        let f = Examples()
        var completed = f.task("Дежурство", 60, at: f.at(7), type: .fixed)
        completed.booking?.travel = 120
        completed.done = true
        let rows = try f.snapshot([completed]).records
        let now = f.at(8, 10)
        let query = "Сегодня встреча до 08:00, дорога 10 мин, перерыв 15 мин, начать в 09:00, проект на 30 мин до 09:30."
        let empty = try answer(query, records: [], now: now)
        #expect(empty.contains("09:00–09:30 · проект"))
        let actual = try answer(query, records: rows, now: now)
        #expect(!actual.contains("09:00–09:30 · проект"))
        #expect(actual.contains("не помещается"))
        let impossible = Mutation(.createTask, data: f.task("Проект", 30, at: f.at(9)))
        #expect(throws: DomainError.collision) { try Schedule.validate(impossible, records: rows, now: now) }

        var settings = Draft("День", kind: .rules)
        settings.category = .routine
        settings.localContext = false
        var policy = DayRules()
        policy.maximum = 1
        settings.rules = policy
        let past = f.task("Истекшее окно", 30, at: f.at(9))
        let pastRows = try f.snapshot([settings, past]).records
        let later = "Сегодня встреча до 08:00, дорога 10 мин, перерыв 15 мин, начать в 10:30, проект на 30 мин до 11:00."
        #expect(try answer(later, records: pastRows, now: f.at(10)).contains("10:30–11:00 · проект"))
        let possible = Mutation(.createTask, data: f.task("Проект", 30, at: f.at(10, 30)))
        try Schedule.validate(possible, records: pastRows, now: f.at(10))
    }

    @Test func mixedDatesAndBoundsAreNotExactWindows() throws {
        let f = Examples()
        let mixed = "Сегодня встреча до 08:00, дорога 10 мин, перерыв 15 мин, начать в 09:00, проект на 30 мин до 09:30 послезавтра."
        let body = try answer(mixed, records: [], now: f.now)
        #expect(body.contains("Уточните") && !body.contains("09:00–09:30"))
        let combined = "Сегодня встреча до 08:00, дорога 10 мин, перерыв 15 мин, начать в 09:00, проект на 30 мин до 09:30 и доклад на 30 мин до 10:00."
        let both = try answer(combined, records: [], now: f.now)
        #expect(both.contains("09:00–09:30 · проект") && both.contains("«доклад» пока не помещается"))
        let unclear = combined.replacingOccurrences(of: " и доклад", with: " / доклад")
        let incomplete = try answer(unclear, records: [], now: f.now)
        #expect(incomplete.contains("Уточните список дел") && !incomplete.contains("09:00–09:30 · проект"))
        for question in [
            "С 15:00 до 16:00 отчёт не менее 30 минут и эссе 20 минут. Перерыв 5 минут. Успею?",
            "С 15:00 до 16:00 отчёт до 30 минут и эссе 20 минут. Перерыв 5 минут. Успею?"
        ] {
            let result = try answer(question, records: [], now: f.now)
            #expect(result.contains("Уточните") && !result.contains("Помещается"))
        }
    }

    @Test func windowSafetyAlsoAppliesAtDialogueEntry() throws {
        let f = Examples()
        let text = "Сегодня встреча до 08:00, дорога 10 мин, перерыв 15 мин, начать в 09:00, проект на 30 мин до 09:30 послезавтра."
        var chat = Conversation()
        guard case .reply(let body) = chat.interpret(text, records: [], now: f.now)
        else { throw DomainError.invalid }
        #expect(body.contains("Уточните") && !body.contains("09:00–09:30"))
    }
}
