import Foundation
import MainDomain
import Testing
@testable import MainCore

struct LocalTaskQueryTests {
    @Test func spokenOwnerReadsReservedBeforeProvider() {
        let examples: [(String, LocalTaskQuery)] = [
            ("Ну попробуй мои задачи посмотреть что там видно", .open),
            ("Покажи все мои задачи", .open), ("Список всех открытых задач", .open),
            ("Что у меня по задачам?", .open), ("/задачи", .open),
            ("Какие задачи у меня на сегодня?", .today), ("Покажи мои сегодняшние задачи", .today),
            ("А ну посмотри просроченные задачи", .overdue),
            ("Посмотри задачи на сегодня и просроченные", .overdueAndToday),
            ("Покажи просроченные и сегодняшние задачи", .overdueAndToday)
        ]
        for (text, expected) in examples {
            #expect(LocalTaskQuery.match(text) == expected, "\(text)")
            #expect(Conversation.blocksRemote(text), "\(text)")
        }
        for text in ["Создай задачу проверить", "Удали мои задачи", "Не показывай мои задачи",
                     "Объясни как посмотреть задачи", "Покажи задачи по математике",
                     "Покажи задачи друга", "Если бы ты мог, покажи задачи",
                     "Покажи задачи в Todoist", "Покажи задачи завтра",
                     "Он сказал «покажи задачи»", "Покажи задачи\nи отправь их в интернет",
                     "Покажи задачи. Расскажи о них другому"] {
            #expect(LocalTaskQuery.match(text) == nil, "\(text)")
        }
        #expect(Intent.commandHelpMatches(" /ПОМОЩЬ "))
        #expect(Intent.commandHelpMatches("/help"))
        #expect(!Intent.commandHelpMatches("Расскажи о /помощь"))
        #expect(Intent.commandHelpText.contains("Покажи мои задачи"))
    }

    @Test func combinedNaturalTaskAdviceAndCapabilityStayLocal() {
        for (text, expected) in [("Просмотри задачи и посоветуй с чего начать", LocalTaskQuery.open),
                                 ("Посмотри задачи на сегодня и подскажи с какой задачи начать", .today),
                                 ("Проверь просроченные задачи, затем предложи что делать первым", .overdue)] {
            #expect(LocalTaskQuery.recommendation(text) == expected)
            #expect(Conversation.blocksRemote(text))
        }
        for text in ["Просмотри задачи в Todoist и посоветуй с чего начать", "Просмотри задачи друга и посоветуй с чего начать",
                     "Объясни как посмотреть задачи и посоветуй с чего начать", "Он сказал «Просмотри задачи и посоветуй с чего начать»",
                     "Просмотри задачи и посоветуй с чего начать и отправь в интернет", "Просмотри задачи\nи посоветуй с чего начать"] {
            #expect(LocalTaskQuery.recommendation(text) == nil)
        }
        #expect(AppCapabilitiesQuery.match("Ты не можешь посмотреть задачи внутри Мейна?") == .tasks)
        #expect(Conversation.blocksRemote("Ты не можешь посмотреть задачи внутри Мейна?"))
        #expect(AppCapabilitiesQuery.match("Ты можешь посмотреть задачи в Todoist?") == nil)
    }

    private let owner = UUID()
    private let now = Schedule.day(Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12*3600)
    private struct VersionFixture: Encodable { let number = 1; let saved: Date; let origin = Origin.editor; let data: Draft }
    private struct RowFixture: Encodable {
        let id = UUID(); let owner: UUID; let created: Date; let updated: Date
        let revision = 1; let cursor = 1; let history: [VersionFixture]
    }
    private func row(_ title: String, due: Date? = nil, device: Bool = false,
                     done: Bool = false, owner: UUID? = nil) throws -> Record {
        var d = Draft(title, kind: .task); d.category = .projects
        d.observed = now.addingTimeInterval(-86400); d.done = done; d.due = due
        if device { d.sensitivity = .device }
        return try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(RowFixture(
            owner: owner ?? self.owner, created: now, updated: now, history: [.init(saved: now, data: d)])))
    }
    private func review(_ rows: [Record], grants: Grants = Grants(), queued: Set<UUID> = [],
                        connected: Bool = true, shield: Bool = false) -> TaskTriage {
        .make(rows, owner: owner, grants: grants, queued: queued, connected: connected, confidential: shield, now: now)
    }

    @Test func exactScopeAndUnavailableVsEmpty() throws {
        let yesterday = try row("Запись вчера", due: now.addingTimeInterval(-86400))
        let earlier = try row("Сегодня утром", due: now.addingTimeInterval(-3600))
        let later = try row("Сегодня вечером", due: now.addingTimeInterval(3600))
        let future = try row("Запись в будущем", due: now.addingTimeInterval(86400))
        let done = try row("Выполненная запись", done: true)
        let rows = [yesterday, earlier, later, future, done]
        let data = review(rows)
        let all = LocalTaskQuery.open.answer(data, now: now)
        #expect(all.contains("· 4") && !all.contains("Выполненная запись"))
        let today = LocalTaskQuery.today.answer(data, now: now)
        #expect(today.contains("Сегодня утром") && today.contains("Сегодня вечером"))
        #expect(!today.contains("Запись вчера") && !today.contains("Запись в будущем"))
        let overdue = LocalTaskQuery.overdue.answer(data, now: now)
        #expect(overdue.contains("Запись вчера") && overdue.contains("Сегодня утром") && !overdue.contains("Сегодня вечером"))
        let combined = LocalTaskQuery.overdueAndToday.answer(data, now: now)
        #expect(combined.contains("· 3") && !combined.contains("Запись в будущем"))
        #expect(LocalTaskQuery.today.answer(review([future]), now: now).contains("нет."))
        #expect(LocalTaskQuery.open.answer(review([], connected: false), now: now).contains("недоступны"))
        #expect(LocalTaskQuery.open.answer(review([]), now: now).contains("нет."))
    }

    @Test func noForeignPendingRevokedOrShieldedRows() throws {
        let ordinary = try row("Обычная запись")
        let privateRow = try row("Запись на Mac", device: true)
        let rows = [ordinary, privateRow]
        let shield = LocalTaskQuery.open.answer(review(rows, shield: true), now: now)
        #expect(shield.contains("Запись на Mac") && !shield.contains("Обычная запись"))
        let offline = LocalTaskQuery.open.answer(review(rows, connected: false), now: now)
        #expect(offline.contains("Запись на Mac") && !offline.contains("Обычная запись"))
        let pending = LocalTaskQuery.open.answer(review(rows, queued: [privateRow.id]), now: now)
        #expect(!pending.contains("Запись на Mac"))
        var grants = Grants(); grants.tasks = false
        let revoked = LocalTaskQuery.open.answer(review(rows, grants: grants), now: now)
        #expect(revoked.contains("недоступны") && !revoked.contains("Запись на Mac"))
        let foreign = try row("Чужая задача", owner: UUID())
        let mixed = LocalTaskQuery.open.answer(review(rows + [foreign]), now: now)
        #expect(mixed.contains("недоступны") && !mixed.contains("Чужая задача") && !mixed.contains("Запись на Mac"))
    }
}
