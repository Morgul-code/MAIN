import Foundation
import Testing
@testable import MainCore

struct CalendarChatRequestTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: .init(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func explicitTextAndVoicePunctuationYieldSameExactFutureDraft() throws {
        let now = date(2026, 12, 26, 22)
        let text = "Добавь в календарь: Тренировка BJJ, завтра в 18:30, 60 минут"
        let spoken = "Мэйн добавь в календарь Тренировка BJJ завтра в 18:30 60 минут"
        for input in [text, spoken, "Добавь в календарь: Тренировка BJJ, 27.12.2026 в 18:30, 60 минут", "Добавь в календарь: Тренировка BJJ, 2026-12-27 в 18:30, 60 минут"] {
            #expect(CalendarChatRequest.matches(input))
            let draft = try #require(CalendarChatRequest.parse(input, now: now, calendar: calendar))
            #expect(draft.title == "Тренировка BJJ")
            #expect(draft.start == date(2026, 12, 27, 18, 30) && draft.end == date(2026, 12, 27, 19, 30))
            #expect(draft.timeZone == "America/Los_Angeles")
        }
    }

    @Test func incompleteExpiredAndAmbiguousReservedWithoutGuessing() {
        let now = date(2026, 12, 26, 22)
        for input in ["Добавь в календарь тренировку", "Добавь тренировку в календарь завтра", "Создай событие в Google Calendar", "Добавь в календарь: Встреча, сегодня в 13:00, 60 минут",
                      "Добавь в календарь: Встреча, 2027-02-31 в 18:30, 60 минут", "Добавь в календарь: Встреча, завтра в 24:10, 60 минут",
                      "Добавь в календарь: Встреча, завтра в 18:30, 900 минут", "Добавь в календарь: Встреча, завтра в 18:30, 60 минут и вторую встречу",
                      "Добавь в календарь: sk-ABCDEFGHIJKLMN, завтра в 18:30, 60 минут"] {
            #expect(CalendarChatRequest.matches(input))
            #expect(CalendarChatRequest.parse(input, now: now, calendar: calendar) == nil)
        }
        #expect(!CalendarChatRequest.matches("Расскажи как добавить событие в календарь"))
        #expect(!CalendarChatRequest.matches("Если надо, добавь в календарь встречу"))
    }

    @Test func invalidDSTGapAndRepeatedClockAreRejected() {
        #expect(CalendarChatRequest.parse("Добавь в календарь: Тест, 2026-03-08 в 02:30, 60 минут", now: date(2026, 3, 7), calendar: calendar) == nil)
        #expect(CalendarChatRequest.parse("Добавь в календарь: Тест, 2026-11-01 в 01:30, 60 минут", now: date(2026, 10, 31), calendar: calendar) == nil)
    }
}
