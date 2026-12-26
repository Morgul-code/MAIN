import Foundation
import MainDomain

/// Ephemeral working context for **only** an explicit task list. Store IDs and
/// revisions, not copied titles, protected tool output, or provider history.
package struct LocalTaskFollowup: Sendable {
    package enum Request: Equatable, Sendable {
        case recommend, relist, continueCurrent, nextTask, choose(String), duration(Int)
    }
    private struct Reference: Equatable, Sendable { let id: UUID; let revision: Int }
    private let displayed: [Reference]
    private var selected: Reference?
    private var askedDuration = false
    private var started = false
    package private(set) var expires: Date

    package init(_ displayed: [TaskTriage.Item], now: Date = Date()) {
        self.displayed = Array(displayed.prefix(30)).map { .init(id: $0.id, revision: $0.record.revision) }
        expires = now.addingTimeInterval(15 * 60)
    }

    package var selectedID: UUID? { selected?.id }

    /// Revalidate all displayed references against both the current triage
    /// and operationally permitted records. Drift or ambiguity is never a
    /// reason to reuse an obsolete title from earlier visible message text.
    private func live(_ review: TaskTriage, records: [Record]) -> [TaskTriage.Item] {
        guard review.available, Set(review.items.map(\.id)).count == review.items.count,
              Set(records.map(\.id)).count == records.count,
              Set(records.map(\.owner)).count <= 1 else { return [] }
        let current = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let index = Dictionary(uniqueKeysWithValues: review.items.map { ($0.id, $0) })
        return displayed.compactMap { ref in
            guard let item = index[ref.id], item.record.revision == ref.revision,
                  let permitted = current[ref.id], permitted == item.record,
                  permitted.current?.isTask == true, permitted.current?.done == false else { return nil }
            return item
        }
    }

    private static func clean(_ input: String) -> String? {
        guard input.count <= 200, !input.contains(where: { $0.isNewline || "\"«»“”`;".contains($0) }) else { return nil }
        return input.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,!? "))
            .replacingOccurrences(of: #"[, ]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:(?:так|ну|мэйн|майн|пожалуйста|окей|хорошо|ладно|а +ну|а) +)+"#,
                                  with: "", options: .regularExpression)
    }

    /// Strong follow-up forms can still be recognized after scope revocation
    /// to ask the owner to refresh instead of forwarding an ambiguous request.
    package static func explicitRequest(_ input: String) -> Request? {
        guard let q = clean(input) else { return nil }
        if Intent.capture(#"^(?:(?:что (?:ты )?(?:посоветуешь|предложишь) (?:сделать |делать )?(?:первым|сначала))|(?:(?:с чего|из чего|с какой задачи|с какой из задач) (?:бы )?(?:(?:ты |мы )?(?:мне )?(?:предложил[а]?|советуешь|посоветуешь|предлагаешь|стоит|лучше|можно|будем|надо) )?(?:начать|начнем|приступить))|(?:какую (?:из )?задач[уи]? (?:выбрать|сделать первой|начать первой))|(?:какая задача (?:первая|важнее|приоритетнее))|(?:что делать первым)|(?:порекомендуй (?:первую задачу|с чего начать)))$"#, q) != nil { return .recommend }
        if Intent.capture(#"^(?:(?:посмотри|покажи|глянь|сверь|перечитай|проверь|вернись к) (?:мои )?(?:список|списку|задачи|задачам) (?:выше|еще раз|которые выше|из списка выше)|(?:список выше|из списка выше|те задачи что выше))$"#, q) != nil { return .relist }
        if Intent.capture(#"^(?:(?:а )?дальше|продолжай|дальше продолжай|продолжим|давай продолжим|что дальше|а что дальше|и дальше|что делать дальше|дальше что|следующий шаг|давай следующий шаг)$"#, q) != nil { return .continueCurrent }
        if Intent.capture(#"^(?:следующая задача|следующую задачу|давай следующую задачу|что дальше по списку|какая следующая задача|что еще из списка|дальше по списку)$"#, q) != nil { return .nextTask }
        if let choice = Intent.capture(#"^(?:(?:давай )?(?:начнем|начнем работу|приступим|начнем заниматься) (?:с|по)|(?:я )?выбираю|(?:давай )?(?:возьмем|выберем|берем) (?:задачу|дело)|(?:первой|первым) (?:будет|сделаем)|выбери задачу) (.+)$"#, q)?.first {
            return .choose(choice)
        }
        return nil
    }

    private func matches(_ name: String, among rows: [TaskTriage.Item]) -> [TaskTriage.Item] {
        let q = name.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,!? "))
        let ref = q.replacingOccurrences(of: "номер ", with: "#")
        if ref.hasPrefix("#") { return rows.filter { Intent.reference($0.record) == ref } }
        guard !q.isEmpty, q.count <= 120, !q.contains(where: { "!?;:".contains($0) }) else { return [] }
        let exact = rows.filter { $0.record.current?.text.normalized == q || $0.record.current?.topic.normalized == q }
        if !exact.isEmpty { return exact }
        let tokens = SearchTerms.tokens(q)
        guard !tokens.isEmpty, tokens.count <= 8,
              tokens.count > 1 || q.count >= 4 || (q.allSatisfy(\.isASCII) && q.count >= 2) else { return [] }
        return rows.filter { row in
            guard let d = row.record.current else { return false }
            let terms = SearchTerms(d)
            return tokens.isSubset(of: terms.words.union(terms.topic))
        }
    }

    package func request(_ input: String, review: TaskTriage, records: [Record], now: Date = Date()) -> Request? {
        guard now < expires else { return nil }
        if let explicit = Self.explicitRequest(input) { return explicit }
        guard let q = Self.clean(input) else { return nil }
        if askedDuration,
           let duration = Intent.capture(#"^(?:(?:примерно|около|есть|у меня есть|могу выделить) )?(\d{1,3}) ?(?:минут[ыуа]?|мин)$"#, q)?.first.flatMap(Int.init),
           (1...720).contains(duration) { return .duration(duration) }
        // Bare references and short topic names are accepted only in the
        // active visible-list scope and only if a real matching record exists.
        guard q.count <= 100,
              Intent.capture(#"^(?:#?[a-f0-9]{6}|(?:с |по |давай |тогда )?[\p{L}\p{N}-]+(?: [\p{L}\p{N}-]+){0,7})$"#, q) != nil else { return nil }
        let candidate = q.replacingOccurrences(of: #"^(?:с|по|давай|тогда) "#, with: "", options: .regularExpression)
        guard !matches(candidate, among: live(review, records: records)).isEmpty else { return nil }
        return .choose(candidate)
    }

    private func ready(_ item: TaskTriage.Item, now: Date) -> Bool {
        guard !item.blocked, let d = item.record.current,
              d.booking?.type != .rest,
              d.booking?.earliest.map({ $0 <= now }) ?? true else { return false }
        if let booking = d.booking, let start = booking.start {
            if start > now { return false }
            if booking.fixed { return booking.end.map { $0 > now } ?? false }
        } else if d.booking?.fixed == true { return false }
        return true
    }

    private func priority(_ item: TaskTriage.Item) -> Int {
        switch item.priority { case .high: 0; case .normal: 1; case .low: 2 }
    }

    private func rank(_ item: TaskTriage.Item) -> Int {
        if item.overdue { return 0 }
        if item.today { return 1 }
        if item.priority == .high { return 2 }
        if item.due != nil { return 3 }
        return 4
    }

    private func best(_ items: [TaskTriage.Item], now: Date) -> TaskTriage.Item? {
        items.filter { ready($0, now: now) }.sorted { lhs, rhs in
            if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
            if lhs.due != rhs.due { return (lhs.due ?? .distantFuture) < (rhs.due ?? .distantFuture) }
            if lhs.priority != rhs.priority { return priority(lhs) < priority(rhs) }
            return lhs.id.uuidString < rhs.id.uuidString
        }.first
    }

    private func line(_ item: TaskTriage.Item) -> String {
        guard let d = item.record.current else { return "Запись недоступна" }
        var result = "«\(d.text)» · \(Intent.reference(item.record))"
        if let due = item.due { result += " · срок \(Intent.dateText(due))" }
        if item.overdue { result += " · просрочено" }
        if item.blocked { result += " · требуется проверить зависимость" }
        return result
    }

    private func step(_ title: String, next: Bool) -> String {
        let q = title.normalized
        func has(_ terms: [String]) -> Bool { terms.contains(where: q.contains) }
        if has(["решить", "задач", "упражнен", "контест", "практик"]) {
            return next ? "Проверь первый решённый пример по условию, выпиши ошибку или сделай ещё один похожий. Если первый не готов — не перескакивай дальше." : "Открой первое условие, выпиши данное и требуемый результат, попробуй решить один пункт самостоятельно."
        }
        if has(["лекц", "прочитать", "повтор", "изуч", "теор", "подготов"] ) {
            return next ? "Закрой конспект и объясни своими словами один тезис; проверь себя на коротком примере. Если есть пробел, вернись к нему." : "Открой материалы именно по этой теме. Выдели один небольшой раздел, выпиши три ключевых тезиса и проверь понимание на примере."
        }
        if has(["реализ", "допис", "код", "программ", "тест", "проект", "баг"]) {
            return next ? "Проверь получившийся результат на одном тестовом примере и зафиксируй, что ещё не работает." : "Открой соответствующий проект или условие. Найди один конкретный незавершённый пункт, сделай небольшое изменение и проверь его тестом."
        }
        if has(["письм", "отклик", "резюме"]) {
            return next ? "Сверь черновик с требованиями и исправь один недостающий пункт; ничего не отправляй без проверки." : "Открой требования и подготовь черновик, начиная с обязательных сведений. Не отправляй, пока не проверишь."
        }
        if has(["сдать", "загруз", "отправ"] ) {
            return next ? "Проверь итоговый файл, название и обязательные поля перед отправкой." : "Открой страницу задания, выпиши обязательные требования и сверяй готовые файлы по ним один за другим."
        }
        return next ? "Сверь первый промежуточный результат с тем, что требовалось в этой задаче; если его ещё нет, заверши первый шаг." : "Определи один проверяемый результат именно этой задачи. Сделай сначала самое небольшое действие, которое приближает к нему."
    }

    private mutating func begin(_ item: TaskTriage.Item, now: Date, recommended: Bool) -> String {
        selected = .init(id: item.id, revision: item.record.revision); askedDuration = false; started = false
        guard let d = item.record.current else { return "Выбранная запись больше недоступна. Покажи список заново." }
        let lead = recommended ? "Я бы начал с " : "Выбрали "
        guard ready(item, now: now) else {
            if item.blocked { return lead + line(item) + ". Пока не начинай: зависимость или исходная запись не подтверждены. Выбери другую задачу или проверь зависимость." }
            if let date = d.booking?.start { return line(item) + ". Это запланированный блок на \(Intent.dateText(date)); не буду предлагать перенос без твоего решения." }
            return line(item) + ". Пока не могу рекомендовать начать: у задачи есть ограничение времени или это отдых. Выбери другую."
        }
        let reason = item.overdue ? "Срок уже прошёл, лучше разобрать это первым." : item.today ? "Задача актуальна сегодня." : item.priority == .high ? "У неё высокий приоритет." : item.due != nil ? (recommended ? "У неё ближайший доступный срок." : "У неё есть обозначенный срок.") : "Из доступных открытых задач это разумный первый шаг."
        let duration = d.booking.map { "В записи указано \($0.minutes) мин." }
        askedDuration = duration == nil
        started = true
        return lead + line(item) + ". " + reason + "\n" + step(d.text, next: false) + "\n" + (duration ?? "Сколько минут у тебя есть сейчас на этот первый шаг?") + "\nПлан и статус задачи не менял."
    }

    package mutating func reply(_ request: Request, review: TaskTriage, records: [Record], now: Date = Date()) -> String {
        guard now < expires else { return "Временный контекст списка истёк. Напиши «Покажи задачи», и я сверю актуальный список на Mac." }
        expires = now.addingTimeInterval(15 * 60)
        let rows = live(review, records: records)
        guard !rows.isEmpty else { return "Из показанного списка сейчас нет доступных актуальных открытых задач. Это не означает, что весь список пуст. Покажи задачи заново; ничего не менял." }
        switch request {
        case .relist:
            let missing = displayed.count - rows.count
            let tail = missing == 0 ? "" : "\n\(missing) прежних записей больше не доступны или изменились. Для полного списка запроси новую сводку."
            return "Повторно сверил показанный список на Mac:\n" + rows.map(line).joined(separator: "\n") + tail + "\nНичего не изменено."
        case .recommend, .nextTask:
            let candidates = request == .nextTask ? rows.filter { $0.id != selected?.id } : rows
            guard let item = best(candidates, now: now) else { return "В показанном списке не вижу другой доступной задачи, которую разумно начинать сейчас: проверь зависимости и запланированные сроки. Ничего не менял." }
            return begin(item, now: now, recommended: true)
        case .choose(let name):
            let candidates = matches(name, among: rows)
            guard candidates.count == 1, let item = candidates.first else {
                return candidates.isEmpty ? "Не нашёл такую доступную задачу в показанном списке. Укажи её точное название или номер # из списка." :
                    "По этой теме несколько задач. Какую берём?\n" + candidates.prefix(5).map(line).joined(separator: "\n")
            }
            return begin(item, now: now, recommended: false)
        case .continueCurrent:
            if let selected {
                guard let item = rows.first(where: { $0.id == selected.id && $0.record.revision == selected.revision }), let d = item.record.current else { return "Выбранная задача изменилась или недоступна. Покажи актуальный список заново." }
                guard ready(item, now: now) else { return begin(item, now: now, recommended: false) }
                if askedDuration {
                    askedDuration = false
                    return line(item) + ". Если времени не уточнили, начни с пробного блока на 15 минут. " + step(d.text, next: false) + "\nЭто рекомендация, не запущенный таймер."
                }
                return line(item) + ". " + step(d.text, next: started) + "\nЯ не отмечал задачу выполненной. Когда закончишь, скажи результат или попроси следующую по списку."
            }
            guard let item = best(rows, now: now) else { return "Нет доступной задачи для начала. Сверь сроки и зависимости в разделе «Задачи»." }
            return begin(item, now: now, recommended: true)
        case .duration(let minutes):
            guard askedDuration, let selected, (1...720).contains(minutes),
                  let item = rows.first(where: { $0.id == selected.id && $0.record.revision == selected.revision }), let d = item.record.current,
                  ready(item, now: now) else { return "Не удалось подтвердить выбранную задачу. Покажи список заново." }
            askedDuration = false; started = true
            return "На " + line(item) + " предлагаю первый блок \(min(minutes, 25)) мин из доступных \(minutes) мин. " + step(d.text, next: false) + "\nЭто рекомендация, не запущенный таймер и не запись в расписании."
        }
    }
}

/// These short formulations are status questions only in the immediately
/// preceding local create-task turn; the application supplies that context.
package enum TaskWriteFollowup {
    package static func isQuestion(_ input: String) -> Bool {
        guard input.count <= 160, !input.contains(where: { $0.isNewline || "\"«»“”`;".contains($0) }) else { return false }
        let q = input.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,!? "))
            .replacingOccurrences(of: #"[, ]+"#, with: " ", options: .regularExpression)
        return Intent.capture(#"^(?:(?:ну|так|а|мэйн|пожалуйста) )*(?:(?:ты )?почему (?:ты )?(?:сам )?не (?:добавляешь|добавил|создаешь|создал|записываешь|записал|сохраняешь|сохранил)(?: (?:сам|задачу|ее|это))?|(?:ты )?(?:уже )?(?:добавил|создал|записал|сохранил) (?:задачу|ее|это))$"#, q) != nil
    }
}
