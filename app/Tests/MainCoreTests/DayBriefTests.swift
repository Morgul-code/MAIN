import Foundation
import MainDomain
import Testing
@testable import MainCore

struct DayBriefTests {
    @Test func prioritizesRealBookingsDeadlinesAndModules() throws {
        let f = Examples()
        var overdue = Draft("Проверить чертёж", kind: .task); overdue.due = f.at(7)
        var today = Draft("Закончить макет", kind: .task); today.due = f.at(18)
        let booked = f.task("Занятие", 60, at: f.at(12), type: .fixed)
        var course = Draft.entry(.course, title: "Синтетический предмет")
        course.course?.parts = [GradePart("Экзамен", "4", "100")]
        course.course?.threshold = "6"; course.course?.rounding = .whole
        var vacancy = Draft.entry(.job, title: "Интервью"); vacancy.vacancy?.stage = .interview
        vacancy.vacancy?.deadline = f.at(25)
        var closed = Draft.entry(.job, title: "Закрыта"); closed.vacancy?.stage = .closed
        var sport = Draft.entry(.workout, title: "Тренировка"); sport.training?.minutes = 70
        sport.training?.load = 7; sport.observed = f.now.addingTimeInterval(-3600)
        let rows = try f.snapshot([overdue, today, booked, course, vacancy, closed, sport]).records
        let result = DayBrief.make(rows, available: true, now: f.now)
        #expect(result.openToday == 3 && result.overdue == 1 && result.noDuration == 2)
        #expect(result.nextBooking?.title.contains("Занятие") == true)
        #expect(result.priorities.first?.title.contains("Проверить чертёж") == true)
        #expect(result.text.contains("Ниже указанного порога") && result.text.contains("Подготовка к собеседованию"))
        #expect(result.lastTraining?.contains("70 мин") == true && !result.text.contains("Закрыта"))
        #expect(DayBrief.isRequest("Сводка дня") && Conversation.blocksRemote("/день"))
        #expect(!DayBrief.isRequest("Как лучше планировать день?"))
        #expect(!DayBrief.make(rows + rows, available: true, now: f.now).available)
        #expect(!DayBrief.make(rows, available: false, now: f.now).available)
    }
}
