import Foundation
import MainDomain

/// A one-operation, literal command. Explicit owner text is authority for a
/// new low-risk local task and its stated deadline only. No model selection,
/// inferred start/duration, external operation, edits or deletes.
package enum SimpleTaskCommand {
    private static let lead = #"^(?:(?:так|ну|вот|давай|окей|слушай|мэйн|пожалуйста|ладно|короче|хорошо|ага|да)[,!. ]+)*"#
    private static let verb = #"(?:добавь|создай|запиши|поставь|сохрани|внеси)"#
    private static let task = #"(?:мне\s+)?(?:новую\s+)?задачу"#
    private static let day = #"(?:сегодня|завтра|послезавтра|\d{4}-\d{2}-\d{2}|\d{2}\.\d{2}\.\d{4})"#
    private static let time = #"\d{1,2}:\d{2}"#
    // Keep the marker and time preposition separate. A precise time without
    // "до"/"к" may be an appointment start, not a deadline.
    private static let dateSpec = #"(?:(на|до|к)\s+)?"# + "(" + day + ")" + #"(?:\s+(?:(в|до|к)\s+)?("# + time + #"))?"#

    package static let clarification = "Назови одну конкретную задачу MAIN. Срок можно указать как «сегодня», «до завтра» или «до 31.12.2026 в 17:00». Для фиксированного занятия или нескольких действий уточни детали отдельно. Ничего не изменено; запрос модели не отправлен."

    /// Reserve potential create-task commands, including incomplete, quoted,
    /// hypothetical and compound ones, so they cannot fall through to a model
    /// or the generic mutation parser. Ordinary talk about tasks is unaffected.
    package static func matches(_ source: String) -> Bool {
        Intent.capture(#"(?:^|\s|[«\"])/задача(?:\b|$)"#, source) != nil ||
        Intent.capture(#"\b"# + verb + #"\b(?:\s+[^\n;?]{0,50}?)?\s+задач[уи]\b"#, source) != nil
    }

    package static func draft(_ source: String, now: Date = Date()) -> Draft? {
        let q = Conversation.clean(source)
        guard matches(source), !source.contains("?"), !source.contains(where: \.isNewline),
              (8...240).contains(q.count),
              !q.contains(where: { "\n?;\"«»“”`".contains($0) }),
              !q.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }),
              Intent.capture(#"\b(?:если|может быть|возможно|наверное|попросил\w*|сказал\w*|предложил\w*|цитирую|не\s+(?:надо|нужно|записывай|добавляй|создавай|сохраняй|сохрани)|(?:и|затем|потом)\s+(?:добавь|создай|запиши|удали|отправь|поставь|сохрани|внеси|переименуй|перенеси|закрой|заверши))\b"#, q.normalized) == nil,
              // Explicit external destinations and sensitive credentials are
              // never copied into a local auto-created task.
              !TodoistCommand.matches(source),
              Intent.capture(#"\b(?:todoist|to-doist|тудуист|тодоист|google calendar|гугл календар\w*|gmail|telegram|телеграм\w*|в календар\w*|в почту|в облако|парол\w*|password|токен\w*|token|секрет\w*|secret|api[-_ ]?ключ\w*|api[-_ ]?key|authorization|bearer)\b|(?:https?://|file:|/Users/|~/|-----BEGIN [\w ]*PRIVATE KEY|[a-z0-9._-]{20,})"#, q.normalized) == nil
        else { return nil }

        var title = "", deadline: Date?
        var hasDate = false
        // Common alternative: "добавь на завтра задачу ...".
        if let c = Intent.capture(lead + verb + #"\s+"# + dateSpec + #"\s+"# + task + #"[: ,]+(.+)$"#, q) {
            guard let due = parsedDate(Array(c.prefix(4)), now: now) else { return nil }
            deadline = due; hasDate = true; title = c[4]
        } else if let c = Intent.capture(lead + "(?:/задача|" + verb + #"\s+"# + task + #")[: ,]+(.+)$"#, q) {
            title = c[0]
        } else {
            return nil
        }

        // A date can precede the task body ("сегодня нужно будет ...") or
        // follow its literal title ("проверить макет до завтра").
        if !hasDate, let c = Intent.capture("^" + dateSpec + #"[: ,]+(.+)$"#, title) {
            guard let due = parsedDate(Array(c.prefix(4)), now: now) else { return nil }
            deadline = due; hasDate = true; title = c[4]
        } else if !hasDate, let c = Intent.capture(#"^(.+?)\s+"# + dateSpec + "$", title) {
            guard let due = parsedDate(Array(c.dropFirst()), now: now) else { return nil }
            deadline = due; hasDate = true; title = c[0]
        }

        // Remove only an obvious dictated need-wrapper and its discourse
        // marker. The owner's description and relative context are retained.
        title = Conversation.clean(title)
        if let c = Intent.capture(#"^(?:мне\s+)?(?:(?:нужно|надо|необходимо)(?:\s+будет)?|будет\s+(?:нужно|надо|необходимо))\s+(.+)$"#, title) {
            title = c[0].replacingOccurrences(of: #"(?i)(?:^|[, ]+)ну[, ]+(?=\S)"#, with: " ", options: .regularExpression)
            title = Conversation.clean(title)
        }
        // A dictated owner-intention wrapper is not part of the task title.
        // Keep the remaining literal action; do not infer a new obligation.
        if let c = Intent.capture(#"^(?:что\s+)?(?:я\s+)?(?:собираюсь|планирую|хочу|должен|должна)\s+(.+)$"#, title) {
            title = Conversation.clean(c[0])
        }
        // Unparsed dates, competing timing, repetition, title-as-instruction,
        // vague assignment or duration remain local clarification; no guess.
        guard (2...180).contains(title.count),
              Intent.capture(#"\b(?:сегодня|завтра|послезавтра|вчера|(?:в|во|на|до|к)\s+(?:(?:следующ\w*|эт\w*|ближайш\w*)\s+)?(?:понедельник\w*|вторник\w*|сред\w*|четверг\w*|пятниц\w*|суббот\w*|воскресен\w*)|ежедневно|еженедельно|каждый|каждую|на следующ\w* недел\w*|через|займет|займёт|продолжительност\w*|полчаса|полтора часа|утром|вечером|днем|днём|после обеда|до обеда|к обеду|в полдень|к полуночи|в полночь|вечера|ночи|утра)\b|\d{1,2}:\d{2}|\d{4}-\d{2}-\d{2}|\d{1,2}\.\d{1,2}|\d+\s*(?:мин(?:ут\w*)?|час\w*|секунд\w*|ч)\b|\d{1,2}\s+(?:января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря)\b|^(?:для|задачу|задачи|это|вот|потом|короче)\b"#, title.normalized) == nil,
              Intent.capture(#"\bи\s+(?:потом|затем)\b|\b(?:в|на)\s+\d{1,2}\s*(?:часов|часа|час|дня|утра|вечера|ночи)\b"#, title.normalized) == nil
        else { return nil }

        var d = Draft(title, kind: .task)
        d.source = "Диалог · команда владельца"
        d.sensitivity = .device
        d.observed = now
        d.due = deadline
        guard (try? d.validate()) != nil else { return nil }
        return d
    }

    private static func parsedDate(_ fields: [String], now: Date) -> Date? {
        guard fields.count == 4 else { return nil }
        let marker = fields[0].normalized, date = fields[1], timeMarker = fields[2].normalized, clock = fields[3]
        guard clock.isEmpty || ["до", "к"].contains(marker) || ["до", "к"].contains(timeMarker) else { return nil }
        return Intent.due(date + (clock.isEmpty ? "" : " " + clock), now: now)
    }
}
