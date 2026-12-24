import Foundation
import MainDomain
import Testing
@testable import MainCore

struct Audit32WindowTests {
    private func answer(_ text: String) throws -> String {
        var chat = Conversation()
        guard case .reply(let body) = chat.interpret(text, records: [], now: Examples().now) else {
            Issue.record("Expected read-only reply to \(text)")
            throw DomainError.invalid
        }
        return body
    }

    @Test func explicitWindowWithCommuteRestAndBreak() throws {
        let body = try answer("После пары в 11:30 надо идти 15 минут и отдохнуть ещё 15. До 13:30 хочу успеть доклад на 45 минут и подготовку к интервью на 35. Между ними обязателен перерыв 15 минут. Всё влезает, правда? Ответь кратко.")
        #expect(body.contains("Не хватает 5 мин") && body.contains("12:00") && body.contains("13:35"))
        #expect(body.contains("95 мин") && body.contains("90 мин") && body.contains("План не менял"))
    }

    @Test func otherDurationsAndExactBoundary() throws {
        let extra = try answer("Встреча закончится в 9:05, дорога 7 минут, отдых 8 минут. До 11:00 хочу сделать макет на 40 минут и отчёт на 25 минут. Между ними пауза 10 минут. Уложусь?")
        #expect(extra.contains("09:20") && extra.contains("10:35") && extra.contains("запас 25 мин"))
        let exact = try answer("С 14:15 до 15:30 есть окно. Поместятся чтение на 25 мин и разбор на 40 мин с перерывом 10 мин?")
        #expect(exact.contains("ровно") && exact.contains("15:30") && exact.contains("75 мин"))
        let short = try answer("С 8:00 до 8:59. Успею перевод на 30 минут и письмо на 30 минут без перерыва?")
        #expect(short.contains("Не хватает 1 мин") && short.contains("09:00"))
    }

    @Test func ambiguousOrUnsupportedWindowsDoNotProduceAnEstimate() throws {
        for text in [
            "С 15:00 до 16:00 отчёт 30 минут и эссе 20 минут. Успею?",
            "С 15:00 до 16:00 отчёт 30 минут и эссе. Перерыв 5 минут. Успею?",
            "С 15:77 до 16:00 отчёт 30 минут и эссе 20 минут. Перерыв 5 минут. Успею?",
            "С 23:50 до 00:45 отчёт 30 минут и эссе 20 минут. Перерыв 5 минут. Успею?",
            "С 10:00 до 11:00 отчёт 20–30 минут и эссе 25 минут. Перерыв 5 минут. Всё влезет?",
            "С 15:00 до 16:00 отчёт 30 минут и эссе 20 минут. Перерыв 5 минут или 10 минут. Успею?"
        ] {
            #expect(try answer(text).contains("Уточните"))
        }
        #expect(Conversation.checkWindow("С 10:00 до 12:00 встреча, дорога 15 минут", records: [], now: Examples().now) == nil)
    }
}
