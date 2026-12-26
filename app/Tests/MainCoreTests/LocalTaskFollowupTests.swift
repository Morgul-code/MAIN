import Foundation
import MainDomain
import Testing
@testable import MainCore

struct LocalTaskFollowupTests {
    private func review(_ rows: [Record], now: Date) throws -> TaskTriage {
        let owner = try #require(rows.first?.owner)
        return TaskTriage.make(rows, owner: owner, grants: Grants(), queued: [], connected: true, confidential: false, now: now)
    }

    @Test func spokenFollowupUsesVisiblePriorityAndUniqueTopic() throws {
        let f = Examples()
        var overdue = f.task("Решить упражнение по синтетической алгебре", 40)
        overdue.due = f.now.addingTimeInterval(-3600)
        var later = f.task("Изучить синтетическую геометрию", 55)
        later.due = f.now.addingTimeInterval(86400); later.priority = .high
        var third = Draft("Проверить синтетический чертёж", kind: .task); third.observed = f.now
        let rows = try f.snapshot([overdue, later, third]).records
        let review = try review(rows, now: f.now)
        var context = LocalTaskFollowup(review.items, now: f.now)
        let recommend = try #require(context.request("Из чего бы ты предложил начать?", review: review, records: rows, now: f.now))
        #expect(recommend == .recommend)
        let answer = context.reply(recommend, review: review, records: rows, now: f.now)
        #expect(answer.contains(overdue.text) && answer.contains("Срок уже прошёл") && answer.contains("40 мин") && !answer.contains(later.text))
        #expect(context.selectedID == rows[0].id)
        let select = try #require(context.request("Давай начнем с синтетической геометрии", review: review, records: rows, now: f.now))
        let choice = context.reply(select, review: review, records: rows, now: f.now)
        #expect(choice.contains(later.text) && context.selectedID == rows[1].id)
        let list = try #require(context.request("Посмотри список выше", review: review, records: rows, now: f.now))
        #expect(list == .relist && context.reply(list, review: review, records: rows, now: f.now).contains(third.text))
        let continuation = try #require(context.request("Дальше продолжай", review: review, records: rows, now: f.now))
        #expect(context.reply(continuation, review: review, records: rows, now: f.now).contains(later.text))
        #expect(context.request("Как приготовить чай?", review: review, records: rows, now: f.now) == nil)
        #expect(context.request("Спасибо", review: review, records: rows, now: f.now) == nil)
    }

    @Test func missingDurationAndAmbiguityStayLocalWithoutInventingTime() throws {
        let f = Examples()
        var first = Draft("Изучить синтетическую топологию", kind: .task); first.observed = f.now
        var second = Draft("Решить синтетическую топологию", kind: .task); second.observed = f.now
        let rows = try f.snapshot([first, second]).records
        let review = try review(rows, now: f.now)
        var context = LocalTaskFollowup(review.items, now: f.now)
        let ambiguous = try #require(context.request("топология", review: review, records: rows, now: f.now))
        #expect(context.reply(ambiguous, review: review, records: rows, now: f.now).contains("несколько задач"))
        #expect(context.selectedID == nil)
        let direct = try #require(context.request(Intent.reference(rows[0]), review: review, records: rows, now: f.now))
        #expect(context.reply(direct, review: review, records: rows, now: f.now).contains("Сколько минут"))
        let duration = try #require(context.request("У меня есть 20 минут", review: review, records: rows, now: f.now))
        #expect(duration == .duration(20))
        let advice = context.reply(duration, review: review, records: rows, now: f.now)
        #expect(advice.contains(first.text) && advice.contains("20 мин") && advice.contains("не запущенный таймер"))
        #expect(context.request("20 минут", review: review, records: rows, now: f.now) == nil)
    }

    @Test func scopeNeverRecoversRevokedOrUndisplayedRecord() throws {
        let f = Examples()
        let shown = f.task("Синтетическая показанная задача", 15)
        let hidden = f.task("Синтетическая непоказанная задача", 20)
        let rows = try f.snapshot([shown, hidden]).records
        let review = try review(rows, now: f.now)
        var context = LocalTaskFollowup(review.items.filter { $0.id == rows[0].id }, now: f.now)
        #expect(context.request(hidden.text, review: review, records: rows, now: f.now) == nil)
        let revoked = context.reply(.relist, review: review, records: [rows[1]], now: f.now)
        #expect(!revoked.contains(shown.text) && !revoked.contains(hidden.text) && revoked.contains("нет доступных"))
        let expired = f.now.addingTimeInterval(901)
        #expect(context.request("Продолжай", review: review, records: rows, now: expired) == nil)
        #expect(context.reply(.recommend, review: review, records: rows, now: expired).contains("истёк"))
    }

    @Test func doesNotRecommendBlockedOrFutureFixedTask() throws {
        let f = Examples()
        let blocker = f.task("Синтетическая подготовка", 20)
        var state = try f.snapshot([blocker])
        let base = state.records
        var blocked = f.task("Синтетическая зависимая задача", 20)
        blocked.booking?.after = base[0].id; blocked.due = f.now.addingTimeInterval(-3600)
        let fixed = f.task("Синтетическая будущая встреча", 20, at: f.at(15), type: .fixed)
        // The native policy must see the actual predecessor while saving the
        // dependent task; a fresh unrelated snapshot correctly rejects it.
        try f.append(blocked, to: &state)
        try f.append(fixed, to: &state)
        let rows = state.records
        let review = try review(rows, now: f.now)
        var context = LocalTaskFollowup(review.items, now: f.now)
        let answer = context.reply(.recommend, review: review, records: rows, now: f.now)
        #expect(answer.contains(blocker.text) && !answer.contains(blocked.text) && !answer.contains(fixed.text))
        let explicit = context.reply(.choose(Intent.reference(rows[1])), review: review, records: rows, now: f.now)
        #expect(explicit.contains("не начинай") && explicit.contains("зависимость"))
    }
    @Test func writeStatusLanguageIsNarrow() {
        for query in ["Ну ты почему сам не добавляешь", "Почему ты не записал задачу?", "Ты уже добавил задачу?"] {
            #expect(TaskWriteFollowup.isQuestion(query))
        }
        for query in ["Почему небо синее?", "Почему ты мне не отвечаешь?", "Если я спрошу почему не добавляешь", "Переведи почему не записал"] {
            #expect(!TaskWriteFollowup.isQuestion(query))
        }
    }

}
