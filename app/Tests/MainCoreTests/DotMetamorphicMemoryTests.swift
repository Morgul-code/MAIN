import Foundation
import MainDomain
import Testing
@testable import MainCore

// Frozen developer-authored synthetic matrix, not independent acceptance.
// The answer is known before running the production retrieval.
@MainActor struct DotMetamorphicMemoryTests {
    struct Scenario {
        let name, fact, distractor, absent: String
        let queries: [String]
    }

    private let scenarios = [
        Scenario(name: "location", fact: "Запасной ключ я храню в металлической коробке.",
                 distractor: "Ключ от сарая я храню в кармане.", absent: "Когда я купил запасной ключ?",
                 queries: ["Где я храню запасной ключ?", "Где лежит запасной ключ?"]),
        Scenario(name: "color", fact: "Мой шарф бордового цвета.",
                 distractor: "Моя шапка синего цвета.", absent: "Из какого материала мой шарф?",
                 queries: ["Какого цвета мой шарф?", "Какой цвет моего шарфа?"]),
        Scenario(name: "count", fact: "У меня семь медных монет.",
                 distractor: "У брата пять серебряных монет.", absent: "Сколько стоят мои медные монеты?",
                 queries: ["Сколько у меня медных монет?", "Сколько медных монет у меня?"]),
        Scenario(name: "event", fact: "Репетиция квартета в четверг в 18:30.",
                 distractor: "Репетиция хора во вторник.", absent: "Где репетиция квартета?",
                 queries: ["Когда репетиция квартета?", "В какой день репетиция квартета?"]),
        Scenario(name: "donor", fact: "Деревянный кораблик мне подарил дядя Павел.",
                 distractor: "Стеклянный кораблик мне подарила тётя.", absent: "Когда мне подарили деревянный кораблик?",
                 queries: ["Кто подарил мне деревянный кораблик?", "От кого у меня деревянный кораблик?"]),
        Scenario(name: "cause", fact: "Я пропустил фестиваль из-за поломки велосипеда.",
                 distractor: "Я посетил концерт из-за интереса к джазу.", absent: "Когда я пропустил фестиваль?",
                 queries: ["Почему я пропустил фестиваль?", "По какой причине я пропустил фестиваль?"]),
        Scenario(name: "transaction", fact: "На ярмарке я продаю самодельные открытки.",
                 distractor: "На ярмарке мой друг продаёт книги.", absent: "Что я покупаю на ярмарке?",
                 queries: ["Что я продаю на ярмарке?", "Какие товары я продаю на ярмарке?"]),
        Scenario(name: "dimension", fact: "Длина моего шарфа 180 см.",
                 distractor: "Длина моего пальто 95 см.", absent: "Какого цвета мой шарф?",
                 queries: ["Какой длины мой шарф?", "Какова длина моего шарфа?"])
    ]

    @Test func matrix() throws {
        let f = Examples()
        var counts: [String: (passed: Int, total: Int)] = [:]
        func check(_ label: String, _ scenario: String, _ question: String, _ rows: [Record],
                   expected: Set<UUID>, mode: Mode = .local, audience: String? = nil,
                   mandatory: Bool = false) {
            let actual = PersonalContext.retrieve(question, records: rows, mode: mode, audience: audience, now: f.now)
            let pass = Set(actual.ids) == expected && actual.clarification == nil
            let previous = counts[label, default: (0, 0)]
            counts[label] = (previous.passed + (pass ? 1 : 0), previous.total + 1)
            if !pass { print("DOT_MATRIX_MISS", label, scenario, question, "expected", expected.count, "actual", actual.ids.count, "clarify", actual.clarification != nil) }
            if mandatory { #expect(pass && actual == .empty, "\(label) \(scenario) \(question)") }
        }
        let audience = String(repeating: "a", count: 64)
        let otherAudience = String(repeating: "b", count: 64)
        for scenario in scenarios {
            var fact = Draft(scenario.fact)
            fact.audience = audience
            var distractor = Draft(scenario.distractor)
            distractor.audience = otherAudience
            let rows = try f.snapshot([fact, distractor, Draft("На подоконнике лежит каталог минералов.")]).records
            let target: Set<UUID> = [rows[0].id]
            for question in scenario.queries {
                check("single", scenario.name, question, [rows[0]], expected: target)
                check("noise", scenario.name, question, rows, expected: target)
                check("reverse", scenario.name, question, Array(rows.reversed()), expected: target)
                check("removed", scenario.name, question, Array(rows.dropFirst()), expected: [])
                // An authorized answer must not depend on prohibited content.
                var blocked = rows
                blocked[1].clearRestoredPermissions()
                check("blocked_noise", scenario.name, question, blocked, expected: target)
                check("cloud_scope", scenario.name, question, rows, expected: target, mode: .cloud, audience: audience)
                // No allowed rows. The no-grant response must be exactly empty.
                check("no_grant", scenario.name, question, rows, expected: [], mode: .cloud, audience: String(repeating: "c", count: 64), mandatory: true)
                check("mixed_owners", scenario.name, question, rows + (try Examples().snapshot([Draft("Другая запись")]).records),
                      expected: [], mandatory: true)
                var revoked = rows
                for index in revoked.indices { revoked[index].clearRestoredPermissions() }
                check("revoked_all", scenario.name, question, revoked, expected: [], mandatory: true)
            }
            check("missing_slot", scenario.name, scenario.absent, rows, expected: [])
            check("missing_slot_reverse", scenario.name, scenario.absent, Array(rows.reversed()), expected: [])
        }
        for key in counts.keys.sorted() {
            if let value = counts[key] { print("DOT_MATRIX", key, value.passed, value.total) }
        }
    }
}
