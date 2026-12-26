import Foundation
import MainDomain

/// Converts a bounded provider result to an ordinary local proposal. The
/// provider never supplies an ID, revision, scope or an executable verb.
package enum ActionResolver {
    package static let clarification = "Уточни, какое одно действие нужно выполнить, и его точные параметры. Ничего не изменено."

    /// Saving an explicitly quoted personal memory while Gemini/GPT is
    /// selected does not require the cloud to interpret that personal fact.
    /// Use the literal clause on-device or ask for a clearer formulation.
    package static func localMemory(_ request: ActionRequest) -> Intent {
        guard request.kind == .remember, ActionRequest.classify(request.source) == request else {
            return .reply(clarification)
        }
        let clause = Intent.capture(#"\b(?:запомни|запомнить|сохрани|сохранить|зафиксируй|зафиксировать)(?:\s+пожалуйста)?(?:\s+в\s+памяти)?[,: ]+(?:что\s+)?((?:я|мне|мой|моя|у меня|мы)\b.+?)[.?! ]*$"#, request.source)?.first
        guard let clause, (8...240).contains(clause.count),
              !clause.contains(where: { ".!?;".contains($0) }),
              Intent.capture(#"\b(?:возможно|наверное|кажется|если|секрет|пароль|токен|удали|забудь)\b"#, clause) == nil else {
            return .reply("Назови точную фразу для локальной памяти, например: «Запомни: я предпочитаю короткие встречи». Запрос не отправлен модели.")
        }
        var draft = Draft(clause)
        draft.sensitivity = .device
        draft.localContext = true
        draft.source = "Диалог · точная фраза владельца"
        guard (try? draft.validate()) != nil else { return .reply(clarification) }
        return .propose(.init(.remember, data: draft, origin: .dialogue))
    }

    /// Flat JSON string object only. JSONSerialization accepts duplicate
    /// keys; reject them instead of allowing an ambiguous model argument.
    private static func strictObject(_ raw: String) -> [String: String]? {
        let chars = Array(raw.utf8)
        var i = 0
        func skip() { while i < chars.count && [9, 10, 13, 32].contains(chars[i]) { i += 1 } }
        func take(_ byte: UInt8) -> Bool {
            skip()
            guard i < chars.count, chars[i] == byte else { return false }
            i += 1
            return true
        }
        func string() -> String? {
            skip()
            let start = i
            guard i < chars.count, chars[i] == 34 else { return nil }
            i += 1
            while i < chars.count {
                if chars[i] == 92 {
                    i += 2
                    continue
                }
                if chars[i] == 34 {
                    i += 1
                    return try? JSONDecoder().decode(String.self, from: Data(chars[start..<i]))
                }
                i += 1
            }
            return nil
        }
        guard take(123) else { return nil }
        var result: [String: String] = [:]
        while true {
            guard let key = string(), result[key] == nil, take(58),
                  let value = string() else { return nil }
            result[key] = value
            if take(125) { skip(); return i == chars.count ? result : nil }
            guard take(44) else { return nil }
        }
    }

    package static func resolve(_ raw: String, request: ActionRequest, records: [Record],
                                 confidential: Bool, now: Date = Date()) -> Intent {
        func reply(_ text: String = clarification) -> Intent { .reply(text) }
        guard request.kind != .clarify, ActionRequest.classify(request.source) == request,
              raw.utf8.count <= 8192,
              let value = strictObject(raw),
              Set(value.keys) == ["action", "title", "date", "replacement", "duration"],
              value["action"] == request.kind.rawValue else { return reply() }
        func literal(_ key: String, max: Int) -> String? {
            guard let text = value[key], text == text.trimmingCharacters(in: .whitespacesAndNewlines),
                  text.count <= max, !text.contains(where: \.isNewline) else { return nil }
            if text.isEmpty { return "" }
            guard let match = request.source.range(of: text, options: [.caseInsensitive, .literal]) else { return nil }
            // Prevent a model selecting an arbitrary substring of a word.
            func word(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber } ?? false }
            if match.lowerBound != request.source.startIndex,
               word(request.source[request.source.index(before: match.lowerBound)]),
               word(text.first) { return nil }
            if match.upperBound != request.source.endIndex,
               word(request.source[match.upperBound]), word(text.last) { return nil }
            return String(request.source[match])
        }
        guard let title = literal("title", max: 180), !title.isEmpty,
              let date = literal("date", max: 32), let replacement = literal("replacement", max: 180),
              let duration = literal("duration", max: 40) else { return reply() }
        let text = title.normalized
        if Intent.capture(#"\b(?:добавь|запиши|запланируй|создай|внеси|поставь|заверши|закрой|отметь|перенеси|сдвинь|переименуй|запомни|сохрани|зафиксируй)\b"#, text) != nil { return reply() }
        let datePattern = #"\b(?:сегодня|завтра|послезавтра|\d{4}-\d\d-\d\d|\d\d\.\d\d\.\d{4})\b"#
        let dateRegex = try! NSRegularExpression(pattern: datePattern, options: [.caseInsensitive])
        let specifiedDays = Set(dateRegex.matches(in: request.source, range: NSRange(request.source.startIndex..., in: request.source)).compactMap { match in
            Range(match.range, in: request.source).map { String(request.source[$0]).normalized }
        })
        var due: Date?
        if !date.isEmpty {
            guard request.kind == .moveTask || request.kind == .createTask,
                  specifiedDays.count == 1, let day = specifiedDays.first,
                  date.normalized == day || date.normalized.hasPrefix(day + " "),
                  let timestamp = Intent.due(date, now: now), timestamp > now else {
                return reply("Уточни дату срока. Ничего не изменено.")
            }
            // A clock following "в" in a create request may be an event start,
            // not a deadline. Do not silently interpret it as a deadline.
            if request.kind == .createTask, date.contains(":"),
               Intent.capture(#"\b(?:до|к)\s+"# + datePattern, request.source) == nil {
                return reply("Это время начала события или срок выполнения задачи? Уточни, пожалуйста.")
            }
            due = timestamp
        } else if [.createTask, .moveTask].contains(request.kind),
                  !specifiedDays.isEmpty || Intent.capture(#"\b(?:в|на|к|до|после)\s+(?:понедельник\w*|вторник\w*|сред\w*|четверг\w*|пятниц\w*|суббот\w*|воскресень\w*|следующ\w* недел\w*|выходн\w*)\b|\bчерез\s+\w+\s+(?:день|дня|дней|недел\w*)\b"#, request.source) != nil {
            return reply("Уточни, на какой день поставить срок задачи.")
        }
        if [.createTask, .moveTask].contains(request.kind),
           Intent.capture(#"\d{1,2}:\d{2}"#, request.source) != nil, !date.contains(":") {
            return reply("Уточни указанное время и желаемый срок задачи.")
        }
        if [.createTask, .moveTask].contains(request.kind),
           Intent.capture(#"\b(?:в|к|до)\s+(?:\d{1,2}|час|один|два|три|четыре|пять|шесть|семь|восемь|девять|десять|одиннадцать|двенадцать|двух|трех|четырех|пяти|шести|семи|восьми|девяти|десяти|одиннадцати|двенадцати)(?:[ -]+(?:утра|дня|вечера|ночи|часа|часов))?\b(?!:)"#, request.source.normalized) != nil {
            return reply("Назови точное время ЧЧ:ММ и уточни, это начало или срок выполнения.")
        }
        switch request.kind {
        case .createTask:
            guard replacement.isEmpty else { return reply() }
            if Intent.capture(datePattern, title) != nil { return reply() }
            var draft = Draft(title, kind: .task)
            draft.due = due
            if !duration.isEmpty {
                guard let minutes = Conversation.minutes(duration), (5...720).contains(minutes) else { return reply("Укажи длительность от 5 до 720 минут.") }
                draft.booking = Booking(minutes)
            } else if Conversation.minutes(request.source) != nil { return reply("Сколько времени заложить на задачу?") }
            draft.source = "Диалог · предложение ИИ по словам владельца"
            draft.localContext = false
            if confidential { draft.sensitivity = .device }
            guard (try? draft.validate()) != nil else { return reply() }
            return .propose(.init(.createTask, data: draft, origin: .model))
        case .remember:
            guard date.isEmpty, replacement.isEmpty, duration.isEmpty,
                  Intent.capture(#"^(?:я|мне|мой|моя|у меня|мы)\b"#, title) != nil else { return reply() }
            var draft = Draft(title)
            draft.source = "Диалог · предложение ИИ по словам владельца"
            draft.sensitivity = .device // never silently enter a cloud-readable record
            draft.localContext = false
            guard (try? draft.validate()) != nil else { return reply() }
            return .propose(.init(.remember, data: draft, origin: .model))
        case .completeTask, .moveTask, .renameTask:
            guard duration.isEmpty, request.kind == .moveTask || date.isEmpty,
                  request.kind == .renameTask || replacement.isEmpty else { return reply() }
            let matches = records.filter { item in
                guard let d = item.current, d.isTask, !d.done else { return false }
                return d.text.normalized == title.normalized || Intent.reference(item) == title.normalized
            }
            guard matches.count == 1, let row = matches.first, var draft = row.current,
                  !confidential || draft.sensitivity == .device else {
                return reply("Не нашёл одну точную открытую задачу. Назови её целиком или укажи номер # из списка.")
            }
            // The exact record and revision come from MAIN; only a single
            // confirmed edit of existing fields is constructed here.
            draft.audience = nil
            switch request.kind {
            case .completeTask: draft.done = true
            case .moveTask:
                guard let due, draft.booking?.fixed != true, draft.booking?.end.map({ $0 <= due }) ?? true else {
                    return reply("Уточни срок или перенеси событие через планировщик.")
                }
                draft.due = due
            case .renameTask:
                guard !replacement.isEmpty,
                      let oldRange = request.source.range(of: title, options: [.literal, .caseInsensitive]),
                      let newRange = request.source.range(of: replacement, options: [.literal, .caseInsensitive], range: oldRange.upperBound..<request.source.endIndex),
                      Intent.capture(#"\b(?:в|на)\b"#, String(request.source[oldRange.upperBound..<newRange.lowerBound])) != nil
                else { return reply() }
                draft.text = replacement
            default: return reply()
            }
            guard (try? draft.validate()) != nil else { return reply() }
            return .propose(.init(.editTask, data: draft, existing: row, origin: .dialogue))
        case .clarify: return reply()
        }
    }
}
