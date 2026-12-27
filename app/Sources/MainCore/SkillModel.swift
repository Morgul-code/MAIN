import Foundation

/// A path is a taxonomy, not an instruction to propagate grades to relatives.
/// Only registered exercises have a trusted grader. No evaluation of user code.
struct Lesson {
    let id: String
    let path: [String]
    let concept: String
    let hint: String
    let generate: @Sendable (Int) -> Exercise

    struct Exercise {
        let prompt: String
        let expected: String
        let explanation: String
        func tokens(_ text: String) -> [String] {
            text.split { $0.isWhitespace || $0 == "," || $0 == "→" }.map(String.init)
        }
        func attempt(_ text: String) -> Bool? {
            let input = tokens(text)
            guard input.count == tokens(expected).count,
                  input.allSatisfy({ Int($0) != nil }) else { return nil }
            return input.compactMap(Int.init) == tokens(expected).compactMap(Int.init)
        }
    }
}

struct SkillModel: Codable {
    enum Level: String, Codable {
        case unknown = "нет данных", learning = "пока не освоено", partial = "частично"
        case mastered = "освоено", stale = "нужна перепроверка", conflict = "противоречие"
    }
    struct Evidence: Codable {
        let id: UUID
        let date: Date
        let variant: Int
        let correct: Bool
        let level: Level
        let gap: String?
    }
    struct Competence: Codable {
        let path: [String]
        var history: [Evidence] = []
        func level(at now: Date) -> Level {
            guard let last = history.last else { return .unknown }
            return now.timeIntervalSince(last.date) > 30 * 86400 ? .stale : last.level
        }
        func confidence(at now: Date) -> Double? {
            guard let last = history.last else { return nil }
            if [.stale, .conflict].contains(level(at: now)) { return 0.25 }
            let support = history.reversed().prefix { $0.correct == last.correct }.count
            return min(0.9, Double(support) * 0.35)
        }
        var repeatedGaps: [String] {
            Dictionary(grouping: history.compactMap(\.gap), by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        }
        mutating func record(_ pending: Pending, correct: Bool, lesson: Lesson, at now: Date) {
            guard !history.contains(where: { $0.id == pending.id }) else { return }
            let old = level(at: now)
            let repeated = history.last?.correct == correct && old != .stale
            let level: Level
            if correct {
                level = repeated ? .mastered : .partial
            } else if old == .mastered {
                level = .conflict
            } else {
                level = repeated ? .learning : .partial
            }
            history.append(.init(id: pending.id, date: now, variant: pending.variant, correct: correct,
                                 level: level, gap: correct ? nil : lesson.hint))
            history = Array(history.suffix(16))
        }
    }
    struct Pending: Codable {
        let id: UUID
        let topic: String
        let variant: Int
    }
    var skills = [String:Competence]()
    var focus: String?
    var pending: Pending?

    func level(_ id: String, now: Date = Date()) -> Level { skills[id]?.level(at: now) ?? .unknown }

    func report(_ catalog: [Lesson], now: Date = Date()) -> String {
        catalog.compactMap { lesson -> String? in
            guard let record = skills[lesson.id], let last = record.history.last else { return nil }
            let score = Int((record.confidence(at: now) ?? 0) * 100)
            let gaps = record.repeatedGaps.joined(separator: " ")
            let status = record.level(at: now).rawValue
            return record.path.joined(separator: " → ") + " · \(status) · уверенность \(score)% (эвристика)\n" +
                "Проверено \(record.history.count) ответов, верных \(record.history.filter(\.correct).count). " +
                "Последний · \(last.date.formatted()) · \(last.id.uuidString.prefix(8)). " +
                (last.gap ?? "Ответ совпал с эталоном.") + (gaps.isEmpty ? "" : "\nПовторяется · " + gaps)
        }.joined(separator: "\n\n")
    }

    /// The caller chooses a target. Skip only confirmed material in that track.
    mutating func practice(_ selected: Lesson, catalog: [Lesson], theory: Bool? = nil, recheck: Bool = false, now: Date = Date()) -> String {
        let track = catalog.filter { $0.path.first == selected.path.first }
        let start = track.firstIndex { $0.id == selected.id } ?? 0
        guard let lesson = track.dropFirst(start).first(where: { recheck || level($0.id, now: now) != .mastered }) else {
            return "Эта часть программы освоена. Выбери новую тему или предложи более сложное задание."
        }
        let previous = skills[lesson.id]
        let level = level(lesson.id, now: now)
        let plan = track.drop(while: { $0.id != lesson.id }).filter { self.level($0.id, now: now) != .mastered }
            .compactMap { $0.path.last }.joined(separator: " → ")
        if pending?.topic != lesson.id {
            let choices = (2...99).filter { variant in !(previous?.history.contains { $0.variant == variant } ?? false) }
            pending = Pending(id: UUID(), topic: lesson.id, variant: choices.randomElement() ?? 2)
        }
        guard let pending else { return "" }
        focus = lesson.id
        let exercise = lesson.generate(pending.variant)
        let instruction = switch level {
        case .mastered: "Перепроверка по запросу"
        case .unknown: "Короткая проверка уровня"
        case .stale, .conflict: "Перепроверка · " + level.rawValue
        default: "Практика · " + level.rawValue
        }
        let hint = previous?.history.last?.correct == false ? lesson.hint + "\n" :
            ((theory ?? (level == .partial)) ? lesson.concept + "\n" : "")
        return lesson.path.joined(separator: " → ") + "\nМаршрут · " + plan + "\n" +
            instruction + "\n" + hint + exercise.prompt + "\nПришли только числа через пробел."
    }

    mutating func grade(_ input: String, catalog: [Lesson], now: Date = Date()) -> String? {
        guard let pending, let lesson = catalog.first(where: { $0.id == pending.topic }) else { return nil }
        let exercise = lesson.generate(pending.variant)
        guard let correct = exercise.attempt(input) else { return nil }
        var record = skills[lesson.id] ?? Competence(path: lesson.path)
        record.record(pending, correct: correct, lesson: lesson, at: now)
        skills[lesson.id] = record
        self.pending = nil
        let next = record.level(at: now) == .mastered ? "Можно перейти дальше." :
            (correct ? "Закрепим на другом примере." : lesson.hint)
        return (correct ? "Верно. " : "Пока нет. ") + "Результат · " + exercise.expected + "\n" +
            exercise.explanation + "\n" + record.level(at: now).rawValue + ". " + next
    }
}

enum StudyCatalog {
    static let lessons: [Lesson] = [
        .init(id: "variables", path: ["JavaScript", "Основы", "Присваивание"],
              concept: "Присваивание числа копирует текущее значение.",
              hint: "Веди отдельную строку для каждой переменной и меняй только левую часть присваивания.") { n in
            .init(prompt: "Что выведет код?\nlet a = \(n); let b = a; a += 2; console.log(b, a);",
                  expected: "\(n) \(n+2)", explanation: "b хранит прежнее число, прибавление меняет только a.")
        },
        .init(id: "closures", path: ["JavaScript", "Функции", "Замыкания"],
              concept: "Замыкание сохраняет доступ к переменной из внешней области видимости.",
              hint: "Отмечай состояние счётчика после каждого вызова. Создание функции и вызов — разные шаги.") { n in
            .init(prompt: "Что выведет код?\nlet x = \(n); const f = () => ++x; console.log(f(), f());",
                  expected: "\(n+1) \(n+2)", explanation: "Оба вызова меняют один x. Префиксный ++ сначала увеличивает число.")
        },
        .init(id: "promises", path: ["JavaScript","Асинхронность","Promise","Цепочки then","Порядок микрозадач"],
              concept: "then ставит обработчик в очередь микрозадач. Новый then зависит от результата предыдущего.",
              hint: "Нарисуй две колонки для синхронного кода и очереди микрозадач.") { n in
            .init(prompt: "В каком порядке появятся числа?\nconsole.log(\(n));\nPromise.resolve().then(() => console.log(1)).then(() => console.log(2));\nconsole.log(0);",
                  expected: "\(n) 0 1 2", explanation: "Сначала выполняется весь текущий скрипт. Первый then запускается после него, второй ждёт завершения первого.")
        },
        .init(id: "await", path: ["JavaScript","Асинхронность","async/await"],
              concept: "await приостанавливает только текущую async-функцию.",
              hint: "Раздели функцию на участки до и после await.") { n in
            .init(prompt: "Что выведет код?\nasync function f(){console.log(1); await 0; console.log(\(n))}\nf(); console.log(0);",
                  expected: "1 0 \(n)", explanation: "До await вызов идёт синхронно, продолжение попадает в очередь микрозадач.")
        },
        .init(id: "algebra", path: ["Математика","Алгебра","Линейные уравнения"],
              concept: "Одинаковая операция с обеими частями уравнения сохраняет равенство.",
              hint: "Сначала изолируй слагаемое с неизвестным, затем раздели на коэффициент.") { n in
            .init(prompt: "Найди x, если 2x + 3 = \(2*n+3).", expected: "\(n)",
                  explanation: "Вычитаем 3 с обеих сторон и делим остаток на 2.")
        }
    ]
}
