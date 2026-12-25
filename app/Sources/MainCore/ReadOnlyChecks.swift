import Foundation
import MainDomain

// Short, read-only calculations on values given explicitly in a question.
// Nothing here creates a course, calendar event, permission or tool call.
extension Conversation {
    static func spans(_ pattern: String, _ q: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return re.matches(in: q, range: NSRange(q.startIndex..., in: q)).map { match in
            (1..<match.numberOfRanges).map { i in
                guard let range = Range(match.range(at: i), in: q) else { return "" }
                return String(q[range])
            }
        }
    }

    static func weightedQuestion(_ raw: String) -> Course? {
        let q = raw.normalized
        guard q.contains("%"), q.contains("вес"),
              q.contains("?") || q.contains("средний балл") || q.contains("посчитай") else { return nil }
        let parts = spans(#"(\p{L}[\p{L}-]+)\s+(\d{1,3}(?:[.,]\d{1,2})?)\s*,?\s*(?:с )?вес(?:ом)?\s+(\d{1,3}(?:[.,]\d{1,2})?)\s*%"#, q)
        guard parts.count >= 2, parts.count == q.filter({ $0 == "%" }).count else { return nil }
        var c = Course()
        c.scale = 100
        c.parts = parts.map { GradePart($0[0], $0[1], $0[2]) }
        c.rounding = .hundredths
        return c
    }

    static func weightedReply(_ course: Course) -> Intent {
        guard let answer = course.result.grade else {
            return .reply("Проверьте баллы и веса. Для среднего нужны все компоненты с суммой весов 100 %.")
        }
        let sum = course.parts.map { $0.score + " × " + $0.percent + " %" }.joined(separator: " + ")
        let value = String(describing: answer).replacingOccurrences(of: ".", with: ",")
        return .reply("По вашим данным средневзвешенный балл до сотых — \(value).\n\(sum) = \(value). Для итоговой оценки нужно правило округления. Записи не менял.")
    }

    // Arithmetic for an explicitly stated window and two consecutive activities.
    // This is independent of the calendar and never asserts that a slot is free.
    private static func capacity(_ q: String) -> Intent? {
        func has(_ pattern: String, in text: String) -> Bool { Intent.capture(pattern, text) != nil }
        let clock = #"(?<!\d)(\d{1,2}):(\d{2})(?!\d)"#
        guard q.count <= 800, q.contains("?"), q.contains("мин"),
              has(#"\b(?:влез\w*|помест\w*|улож\w*|вместит\w*|успею|успеем|хватит)\b"#, in: q),
              has(#"\b(?:с|начало в|старт в|после \p{L}+ в|(?:пара|встреча|семинар|занятие|лекция|тренировка) (?:до|закончится в|заканчивается в)) "# + clock, in: q)
        else { return nil }
        let times = spans(clock, q)
        guard times.count == 2, has(clock + #".*?\b(?:до|к) "# + clock, in: q) else { return nil }
        let clarify = Intent.reply("Уточните границы окна в пределах одного дня, длительность обоих дел и перерыва в минутах. Дорогу и отдых до начала укажите отдельно, если они нужны.")
        func minute(_ components: [String]) -> Int? {
            guard let h = Int(components[0]), let m = Int(components[1]), h < 24, m < 60 else { return nil }
            return h * 60 + m
        }
        guard let from = minute(times[0]), let until = minute(times[1]), from < until,
              !has(#"\b(?:или|вместо|примерно|около|одновременно|параллельно|час\w*|полчаса|дважды|занят[аы]?|календар\w*)\b|\bпо \d|\d\s*[-–—.,]\s*\d|-\s*\d"#, in: q),
              !has(#"\b(?:не менее|не меньше|не более|не больше|как минимум|как максимум|минимум|максимум|до|от)\s+\d+\s*(?:минут[ыуа]?|мин)\b"#, in: q)
        else { return clarify }
        let text = q.replacingOccurrences(of: clock, with: " ", options: .regularExpression)
        let values = spans(#"([^\d]*)(\d+)(?:\s*(минут[ыуа]?|мин)\b|(?=[.,;?!]|$))"#, text)
        guard values.count == spans(#"(\d+)"#, text).count else { return clarify }
        let travel = #"\b(?:идти|ехать|дорог\w*|путь|пешком)\b"#
        let rest = #"\b(?:отдых\w*|отдохнуть|передохнуть)\b"#
        let pause = #"\b(?:перерыв\w*|пауз\w*)\b"#
        var lead = 0, tasks: [Int] = [], gap: Int?
        var seenTravel = false, seenRest = false
        for value in values {
            let prefix = value[0]
            guard let minutes = Int(value[1]), minutes <= 720,
                  !value[2].isEmpty || (lead > 0 && prefix.hasSuffix("еще ")) ||
                    (!tasks.isEmpty && prefix.hasSuffix("на ")) else { return clarify }
            let commuting = has(travel, in: prefix)
            let resting = has(rest, in: prefix)
            let between = has(pause, in: prefix) || (resting && prefix.contains("между"))
            if commuting {
                guard !seenTravel, tasks.isEmpty, !resting, !between else { return clarify }
                seenTravel = true
                lead += minutes
            } else if between {
                guard gap == nil, !prefix.contains("без ") else { return clarify }
                gap = minutes
            } else if resting {
                guard !seenRest, tasks.isEmpty else { return clarify }
                seenRest = true
                lead += minutes
            } else {
                guard minutes > 0 else { return clarify }
                tasks.append(minutes)
            }
        }
        if has(#"\bбез (?:перерыва|паузы)\b"#, in: text), gap == nil { gap = 0 }
        guard tasks.count == 2, let gap, seenTravel == has(travel, in: text),
              !has(rest, in: text) || seenRest || text.contains("между") else { return clarify }
        let start = from + lead, needed = tasks.reduce(gap, +), finish = start + needed
        guard start < until, finish < 1440 else { return clarify }
        let delta = until - finish
        let verdict = delta < 0 ? "Не хватает \(-delta) мин." :
            delta == 0 ? "Помещается ровно, без запаса." : "Помещается, запас \(delta) мин."
        return .reply("\(verdict) По указанным условиям начало в \(Planner.clock(start)), конец в \(Planner.clock(finish)). Нужно \(needed) мин, доступно \(until - start) мин. План не менял.")
    }

    static func checkWindow(_ input: String, records: [Record], now: Date) -> Intent? {
        let q = input.normalized
        if let result = capacity(q) { return result }
        guard q.contains("дорог"), q.contains("перерыв"),
              let day = Intent.capture(#"\b(сегодня|завтра|послезавтра)\b"#, q)?.first,
              let finish = Intent.capture(#"\b(?:пара|встреча|тренировка|лекция|семинар|работа|занятие)\s+до\s+(\d{1,2}:\d\d)"#, q)?.first,
              let commute = Intent.capture(#"\bдорог\w*\s+(\d{1,3})\s*мин"#, q)?.first.flatMap(Int.init),
              let gap = Intent.capture(#"\bперерыв\w*\s+(\d{1,3})\s*мин"#, q)?.first.flatMap(Int.init),
              let proposed = Intent.capture(#"\b(?:начать|начнем|стартовать|успею|приступить) (?:в )?(\d{1,2}:\d\d)"#, q)?.first
        else { return nil }
        let days = Set(spans(#"\b(сегодня|завтра|послезавтра)\b"#, q).compactMap(\.first))
        guard days.count == 1, Intent.capture(#"\b(или|примерно|около)\b"#, q) == nil else {
            return .reply("Уточните один день и однозначные времена. Пока окна не рассчитаны.")
        }
        func time(_ t: String) -> Date? { Intent.due(day + " " + t, now: now) }
        guard let end = time(finish), let requested = time(proposed), commute <= 180, gap <= 90 else {
            return .reply("Уточните время окончания, дорогу и перерыв в минутах.")
        }
        let date = Schedule.day(end)
        var rules = Schedule.rules(records)
        if !records.contains(where: { $0.current?.rules != nil }) { rules.buffer = gap }
        else { rules.buffer = max(gap, rules.buffer) }
        let earliest = max(now, end.addingTimeInterval(Double(commute + rules.buffer) * 60))
        guard Schedule.day(earliest) == date else { return .reply("После дороги и перерыва в этот день времени уже не остаётся.") }
        // A completed block can still occupy the owner's return journey and
        // recovery buffer. Use the same rule as actual schedule validation.
        var busy = records.compactMap { row -> Booking? in
            guard let d = row.current else { return nil }
            return d.done ? Schedule.returning(d, now: now, gap: rules.buffer) : d.booking
        }
        var needsEnd = false
        if let stop = Intent.capture(#"\b(?:отдых|обед) с (\d{1,2}:\d\d)(?: до (\d{1,2}:\d\d))?"#, q) {
            guard let start = time(stop[0]) else { return .reply("Уточните начало отдыха.") }
            let known = busy.first { $0.type == .rest && $0.start == start }?.end
            let until = stop[1].isEmpty ? known : time(stop[1])
            guard (until ?? .distantFuture) > start else { return .reply("Уточните окончание отдыха.") }
            needsEnd = until == nil
            let boundary = until ?? Schedule.day(start, plus: 1)
            busy.append(Booking(Int(boundary.timeIntervalSince(start) / 60), start: start, type: .rest))
        }
        var lines = [requested < earliest ?
                     "В \(proposed) ещё рано. С учётом дороги и перерыва начать можно не раньше \(Planner.time(earliest))." :
                     "После дороги и перерыва нижняя граница — \(Planner.time(earliest))."]
        let items = spans(#"(?:^|[.,;]\s*|\bи\s+)([\p{L} -]{2,60}?) на (\d{1,3}) мин\w*(?: нуж\w*)? до (\d{1,2}:\d\d)"#, q)
        let statedWindows = spans(#"\bна (\d{1,3}) мин\w*(?: нуж\w*)? до (\d{1,2}:\d\d)"#, q)
        guard !items.isEmpty, items.count == statedWindows.count else {
            return .reply(lines[0] + " Уточните список дел: для каждого отдельно укажите название, длительность и срок.")
        }
        var tasks: [(String, Int, Date)] = []
        for fields in items {
            guard let duration = Int(fields[1]), (5...720).contains(duration), let due = time(fields[2])
            else { return .reply("Уточните длительности и сроки.") }
            tasks.append((fields[0], duration, due))
        }
        var count = busy.filter {
            !$0.fixed && ($0.end ?? .distantPast) > now && $0.start.map { Schedule.day($0) == date } == true
        }.count
        var waiting = false
        for (title, minutes, deadline) in tasks.sorted(by: { $0.2 < $1.2 }) {
            var block = Booking(minutes)
            block.earliest = max(earliest, requested)
            if count < rules.maximum,
               let fit = Planner.place(block, due: deadline, day: date, now: now, rules: rules, busy: busy),
               let start = fit.start, let end = fit.end {
                busy.append(fit)
                count += 1
                lines.append("\(Planner.time(start))–\(Planner.time(end)) · \(title)")
            } else {
                lines.append("«\(title)» пока не помещается в известные окна.")
                waiting = true
            }
        }
        if waiting && needsEnd { lines.append("Когда закончится отдых? Тогда можно проверить следующее окно.") }
        lines.append("Это расчёт по указанным условиям, в план ничего не добавлено.")
        return .reply(lines.joined(separator: "\n"))
    }
}
