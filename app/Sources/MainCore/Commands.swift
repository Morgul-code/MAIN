import Foundation
import MainDomain

package enum Intent: Sendable {
    case propose(Mutation)
    case reply(String)
    case chat

    package static var zone: TimeZone { TimeZone(identifier: "Europe/Moscow")! }
    package static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = zone
        formatter.dateFormat = "dd.MM.yyyy HH:mm"
        return formatter.string(from: date) + " МСК"
    }

    package static func due(_ source: String, now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = source.normalized.replacingOccurrences(of: " в ", with: " ").split(separator: " ")
        guard let first = parts.first, parts.count <= 2 else { return nil }
        var base: Date?
        if let n = ["сегодня", "завтра", "послезавтра"].firstIndex(of: String(first)) {
            base = calendar.date(byAdding: .day, value: n, to: now)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = first.contains(".") ? "dd.MM.yyyy" : "yyyy-MM-dd"
            formatter.isLenient = false
            if let d = formatter.date(from: String(first)), formatter.string(from: d) == first { base = d }
        }
        let time = (parts.count == 2 ? String(parts[1]) : "23:59").split(separator: ":", omittingEmptySubsequences: false)
        guard let base, time.count == 2, let h = Int(time[0]), let m = Int(time[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return calendar.date(bySettingHour: h, minute: m, second: 0, of: base)
    }

    private static func clean(_ s: String) -> String {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 1, (text.first == "«" && text.last == "»") || (text.first == "\"" && text.last == "\"") {
            return String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    static func capture(_ pattern: String, _ input: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input))
        else { return nil }
        return (1..<match.numberOfRanges).map { i in
            guard let range = Range(match.range(at: i), in: input) else { return "" }
            return String(input[range])
        }
    }

    package static func reference(_ item: Record) -> String { "#" + item.id.uuidString.prefix(6).lowercased() }

    package static func commandHelpMatches(_ source: String) -> Bool {
        ["/помощь", "/help"].contains(source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    package static let commandHelpText = """
            Что сегодня делать?
            Мне нужно проверить проект до завтра, займёт 40 минут
            Завтра с 10:00 до 11:30 обязательная пара по физике
            По физике: тест 7 вес 40%, экзамен 9 вес 60%, порог 6, округление до целого
            Нашёл стажировку Орион, стек Swift, SQL, формат удалённо
            Вернулся с борьбы
            Подведи итоги дня
            /неделя — локальная сводка задач, учёбы, карьеры и тренировок
            /карьера и /тренировки — локальные сводки модулей
            /цели — связанные шаги и сроки пересмотра целей
            /приоритеты — оперативный разбор задач
            /внимание — локальный обзор сигналов; /внимание обновить — повторная проверка задач и плана
            /сегодня — центр дня: план, свободные окна, срочные дела
            /почта и /календарь — открыть соответствующий сервис
            /gmail, /todoist, /calendar — агентное чтение после разрешения
            /drive — просмотр файлов Google Drive; /сервис-запись — действия с подключёнными сервисами
            Заверши задачу в Todoist: название — выбрать и проверить конкретную открытую задачу
            /проекты — управление локальными проектами
            /автоматизации — расписание проверок MAIN
            /агент Подготовь план проекта — локальный черновик нескольких действий для одной проверки и сохранения
            Автопилот: посмотри мои задачи и составь план — локальный агент в текущем чате (после разрешения)
            Облачный агент: создай задачу Проверить синтетический макет — одно обезличенное предложение выбранной модели
            Создай изображение: описание — локальный FLUX.2; /изображение облако: описание — Cloudflare preview
            Запиши в инбокс мыслей: проверить макет до завтра — карточка с выбором задачи, заметки или события

            Создай задачу Подготовить макет до завтра в 17:00
            Покажи мои задачи
            Какие задачи у меня на сегодня?
            Покажи просроченные задачи
            Добавь задачу в Todoist: Подготовить доклад — если разрешено в Сервисах
            Добавь в календарь: тренировка, завтра в 18:30, 60 минут — откроется форма для проверки (местное время Mac)
            Перенеси задачу Подготовить макет на 2027-02-01 09:00
            Переименуй задачу Подготовить макет в Проверить макет
            Заверши задачу Проверить макет
            Верни задачу Проверить макет
            Удали задачу Проверить макет
            Запомни: на проекте «Орион» встречи по средам
            Что ты помнишь?
            /сверить #номер — сохранённая карточка без модели
            Забудь #номер

            Простые явно указанные задачи могут сохраняться автоматически. Остальные изменения требуют подтверждения. Без времени срок назначается на 23:59 МСК.
            """

    package static func parse(_ raw: String, in records: [Record], now: Date = Date(),
                              deviceOnly: Bool = false) -> Intent {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let local = spokenPlan(line, now: now, deviceOnly: deviceOnly) { return local }
        let tasks = records.filter { $0.current?.isTask == true }
        let memory = records.filter { $0.current?.isTask == false }
        let restricted = "В конфиденциальном режиме можно менять только записи «Только на Mac»."
        let missing = "Уточните точное название или короткий номер с # из списка. Ничего не изменено."
        let dateHelp = "Уточните срок. Подойдёт «завтра в 15:00» или «2027-01-20 18:30». Время московское."
        func find(_ name: String, _ pool: [Record]) -> Record? {
            let text = clean(name).normalized
            let found = pool.filter { reference($0) == text || $0.current?.text.normalized == text }
            return found.count == 1 ? found.first : nil
        }
        if commandHelpMatches(line) { return .reply(commandHelpText) }
        if let _ = capture(#"^(?:/задачи|(?:покажи |список |какие )?(?:мои |у меня )?(?:задачи|задач))[\?!.]?$"#, line) {
            if tasks.isEmpty { return .reply("Пока нет задач. Напишите «Создай задачу Проверить макет до завтра».") }
            let rows = tasks.sorted { ($0.current?.due ?? .distantFuture) < ($1.current?.due ?? .distantFuture) }
            return .reply(rows.prefix(30).compactMap { task in
                guard let d = task.current else { return nil }
                let deadline = d.due.map { " · " + dateText($0) } ?? ""
                return "\(d.done ? "✓" : "○") \(reference(task))  \(d.text)\(deadline)"
            }.joined(separator: "\n") + (rows.count > 30 ? "\nОстальные задачи доступны в разделе «Задачи»." : ""))
        }
        if ["что ты помнишь?", "что ты помнишь", "/память", "покажи память"].contains(line.normalized) {
            guard !memory.isEmpty else { return .reply("В памяти пока нет записей.") }
            return .reply(memory.prefix(20).compactMap { row in
                row.current.map { "\(reference(row)) · \($0.kind.rawValue) · \($0.confidence.rawValue) · \($0.text)" }
            }.joined(separator: "\n"))
        }
        if let c = capture(#"^(?:запомни|/запомни)\s*[: ,]\s*(.+)$"#, line) {
            var draft = Draft(clean(c[0]))
            draft.source = "Диалог · со слов владельца"
            if deviceOnly { draft.sensitivity = .device }
            if let guess = capture(#"^(?:гипотеза|как гипотезу)\s*[: ,]\s*(.+?)\s*;\s*проверка:\s*(.+)$"#, c[0]) {
                draft.kind = .hypothesis
                draft.text = clean(guess[0])
                draft.verification = clean(guess[1])
                draft.confidence = .tentative
            } else if capture(#"^(?:что\s+)?(?:как гипотезу|гипотеза|возможно|наверное|кажется|предполагаю|может быть|я думаю|мне кажется)\b"#, clean(c[0])) != nil {
                return .reply("Как проверить предположение? Напишите «Запомни гипотеза: …; проверка: …» или откройте редактор памяти.")
            }
            return .propose(.init(.remember, data: draft, origin: .dialogue))
        }
        if let c = capture(#"^(?:забудь|/забудь)\s+(.+)$"#, line) {
            guard let record = find(c[0], memory) else { return .reply(missing) }
            if deviceOnly && record.current?.sensitivity != .device { return .reply(restricted) }
            return .propose(.init(.forget, existing: record, origin: .dialogue))
        }
        if let c = capture(#"^(?:/задача|(?:создай|добавь|запиши|поставь) (?:новую )?задачу)\s*[: ,]\s*(.+)$"#, line) {
            var draft = Draft(clean(c[0]), kind: .task)
            draft.source = "Диалог · команда владельца"
            if deviceOnly { draft.sensitivity = .device }
            if let fields = capture(#"^(.+?)\s+(?:до|к|на)\s+((?:сегодня|завтра|послезавтра|\d{4}-\d\d-\d\d|\d\d\.\d\d\.\d{4}).*)$"#, c[0]) {
                guard let date = due(fields[1], now: now) else { return .reply(dateHelp) }
                draft.text = clean(fields[0])
                draft.due = date
            } else if capture(#"\s+(?:до|к)\s+\S+"#, c[0]) != nil { return .reply(dateHelp) }
            return .propose(.init(.createTask, data: draft, origin: .dialogue))
        }
        if let c = capture(#"^(заверши|закрой|выполни|верни|открой|удали|переименуй|перенеси) задачу\s+(.+)$"#, line) {
            let action = c[0].normalized
            var name = c[1], change = ""
            if action == "переименуй" || action == "перенеси" {
                let pattern = action == "перенеси" ? #"^(.+)\s+на\s+(.+)$"# : #"^(.+?)\s+в\s+(.+)$"#
                guard let parts = capture(pattern, name) else { return .reply("Уточните изменение. Примеры команд есть в /помощь.") }
                name = parts[0]
                change = clean(parts[1])
            }
            guard let item = find(name, tasks), var draft = item.current else { return .reply(missing) }
            if deviceOnly && draft.sensitivity != .device { return .reply(restricted) }
            draft.audience = nil
            switch action {
            case "удали": return .propose(.init(.removeTask, existing: item, origin: .dialogue))
            case "переименуй": draft.text = change
            case "перенеси":
                guard let date = due(change, now: now) else { return .reply(dateHelp) }
                draft.due = date
            case "верни", "открой": draft.done = false
            default: draft.done = true
            }
            return .propose(.init(.editTask, data: draft, existing: item, origin: .dialogue))
        }
        if line.contains("\n") && capture(#"^(?:создай|запомни|забудь|удали|добавь)\b"#, line) != nil ||
            line.hasPrefix("/") && !["/лимит", "/ошибка"].contains(line) ||
            capture(#"^(?:запомни|забудь|(?:создай|добавь|поставь|запиши|удали|перенеси|закрой|заверши|открой|выполни|верни|переименуй)\s+(?:новую\s+)?задачу)\b"#, line) != nil {
            return .reply("Команда не распознана. Посмотрите /помощь. Изменений нет.")
        }
        return .chat
    }

    /// Bounded local command for natural dictated scheduling requests.
    /// No guessed duration/start, no model call. Ordinary quoted or
    /// hypothetical discussion is not an instruction to create a task.
    package static func spokenPlan(_ input: String, now: Date = Date(), deviceOnly: Bool = false) -> Intent? {
        let line = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!")))
        guard !line.contains("\n"), !line.contains("?"),
              !line.contains(where: { "\"«»“”`".contains($0) }) else { return nil }
        let day = #"(?:сегодня|завтра|послезавтра|\d{4}-\d\d-\d\d|\d\d\.\d\d\.\d{4})"#
        let filler = #"(?:(?:ну|да|ага|хорошо|окей|слушай|мэйн|короче|тоже неплохо|все хорошо)[,!. ]+)*"#
        let verb = #"(?:запиши|добавь|внеси|поставь)"#
        let plan = #"(?:как план|в план|в список дел)"#
        let suffix = #"(?:[, ]+(?:короче|пожалуйста))*$"#
        var title = "", planned = "", stated = ""
        if let c = capture("^" + filler + verb + " " + plan + " на (" + day + ")[: ,]+(.+?)" + suffix, line) {
            planned = c[0]; title = c[1]
        } else if let c = capture("^" + filler + "(?:(" + day + ") )?" +
            #"(?:мне (?:нужно|надо|необходимо)|я (?:должен|должна|планирую)) (.+?)[,; ]+"# +
            verb + " (?:это )?" + plan + " на (" + day + ")" + suffix, line) {
            stated = c[0]; title = c[1]; planned = c[2]
        } else {
            // Reserve an unambiguous but incomplete command; do not ask a
            // cloud model to pretend it has created a local task.
            if capture("^" + filler + verb + " (?:это )?" + plan + " на " + day + suffix, line) != nil {
                return .reply("Какую задачу добавить в план? Назовите её.")
            }
            return nil
        }
        title = clean(title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!"))))
        guard !title.isEmpty, title.count <= 240 else { return .reply("Назовите одну конкретную задачу для плана.") }
        guard capture(#"\b(?:если|может быть|возможно|наверное|сказал[аи]?|попросил[аи]?|не (?:надо|нужно|записывай|добавляй))\b"#, title) == nil,
              capture(#"\b(?:сегодня|завтра|послезавтра|\d{1,2}:\d{2})\b"#, title) == nil else {
            return .reply("Уточните название задачи и дату, а время занятия — отдельно. Изменений нет.")
        }
        guard let deadline = due(planned, now: now),
              stated.isEmpty || due(stated, now: now) == deadline else {
            return .reply("Названы разные даты. На какой день добавить задачу?")
        }
        var draft = Draft(title, kind: .task)
        draft.source = "Диалог · команда владельца"
        draft.due = deadline
        if deviceOnly { draft.sensitivity = .device }
        guard (try? draft.validate()) != nil else { return .reply("Уточните задачу. Изменений нет.") }
        return .propose(.init(.createTask, data: draft, origin: .dialogue))
    }
}
