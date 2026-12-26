import Foundation
import MainDomain

/// A temporary conversational plan, never a saved task until all parameters
/// are confirmed by the owner through the normal Workspace review.
struct AppointmentDraft {
    let title: String
    let day: Date
    var start: Date?
    var duration: Int?
    var outbound: Int?
    var inbound: Int?

    static let weekdays = #"понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье"#
    static let days = #"сегодня|завтра|послезавтра|\d{4}-\d\d-\d\d|\d\d\.\d\d\.\d{4}"#
    static let times = #"\d{1,2}:\d{2}|\d{1,2}\s+(?:утра|вечера|дня|ночи)"#
    static let amount = #"(?:\d{1,3}\s*(?:минут[ыуа]?|мин|часа?|часов|ч)\b(?:\s*\d{1,2}\s*мин\w*)?|(?:минут[ыуа]?|мин)\s+\d{1,3}\b|полчаса|полтора часа|час с половиной|(?:один|два|три|четыре|пять|десять|двадцать|тридцать|сорок|пятьдесят|шестьдесят)\s+(?:минут[ыуа]?|час[ао]?в?)|\d{1,2}:\d{2})"#

    private static func clock(_ text: String) -> String? {
        if let c = Intent.capture(#"^(\d{1,2}):(\d{2})$"#, text), let h = Int(c[0]), let m = Int(c[1]),
           (0...23).contains(h), (0...59).contains(m) { return String(format: "%02d:%02d", h, m) }
        if let c = Intent.capture(#"^(\d{1,2})\s+(утра|вечера|дня|ночи)$"#, text),
           let h = Int(c[0]), (1...12).contains(h) {
            let period = c[1].normalized
            let hour = h % 12 + (["вечера", "дня"].contains(period) ? 12 : 0)
            return String(format: "%02d:00", hour)
        }
        return nil
    }

    private static func minutes(_ raw: String, clockMeansDuration: Bool = false) -> Int? {
        let q = raw.normalized
        if let c = Intent.capture(#"^(?:минут[ыуа]?|мин)\s+(\d{1,3})$"#, q) { return Int(c[0]) }
        if clockMeansDuration, let c = Intent.capture(#"^(\d{1,2}):(\d{2})$"#, q),
           let h = Int(c[0]), let m = Int(c[1]), m < 60 { return h * 60 + m }
        return Conversation.minutes(q)
    }

    static func begin(_ input: String, now: Date) -> Self? {
        let q = input.normalized
        // Explicit first-person intention to attend an event, not arbitrary
        // advice, quoted instructions or a past/hypothetical account.
        guard (8...600).contains(input.count), !input.contains(where: { "\n\"«»".contains($0) }),
              Intent.capture(#"\b(?:если бы|представь|допустим|сказал[аи]?|попросил[аи]?|не (?:хочу|планирую|собираюсь|пойду|нужно|надо)|может быть|не уверен)\b"#, q) == nil,
              let what = Intent.capture(#"\b(?:(?:я|мне)\s+)?(?:хочу|собираюсь|планирую|нужно|надо|должен|должна)\s+(пойти|сходить|поехать|посетить|идти|быть|попасть|встретиться|съездить)\s+(.+)$"#, input)
        else { return nil }
        let clockPart = Intent.capture(#"\b(?:в|начало в|начинается в)\s+("# + times + ")", q)?.first
        let hhmm = clockPart.flatMap(clock)
        var date: Date?
        if let c = Intent.capture(#"\b("# + days + #")\b"#, q)?.first {
            date = Intent.due(c, now: now).map { Schedule.day($0) }
        } else if let c = Intent.capture(#"\b(?:в|на)\s+("# + weekdays + #")\b"#, q)?.first {
            let names = ["воскресенье","понедельник","вторник","среду","четверг","пятницу","субботу"]
            guard let target = names.firstIndex(of: c) else { return nil }
            let current = Schedule.calendar.component(.weekday, from: now) - 1
            var delta = (target - current + 7) % 7
            if delta == 0, let hhmm,
               let today = Intent.due("сегодня " + hhmm, now: now), today <= now { delta = 7 }
            date = Schedule.day(now, plus: delta)
        }
        guard let day = date, day >= Schedule.day(now) else { return nil }
        let title = Conversation.clean((what[0] + " " + what[1])
            .replacingOccurrences(of: #"\b(?:в|на)\s+("# + weekdays + #")\b"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\b(?:в|на)?\s*("# + days + #")\b"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\b(?:в|начало в|начинается в)\s+("# + times + ")", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        guard (5...150).contains(title.count) else { return nil }
        let start = hhmm.flatMap { Intent.due(Planner.dateLabel(day) + " " + $0, now: now) }
        guard start.map({ $0 > now }) ?? true else { return nil }
        return .init(title: title, day: day, start: start)
    }

    var question: String {
        if start == nil { return "Черновик: «\(title)», \(Planner.dateLabel(day)). Во сколько начинается событие? Пока ничего не сохранено." }
        let head = "Черновик: «\(title)», \(Intent.dateText(start!))."
        var fields: [String] = []
        if duration == nil { fields.append("сколько длится само событие вместе с подготовкой") }
        if outbound == nil { fields.append("сколько минут дорога туда") }
        if inbound == nil { fields.append("сколько минут обратно (или к какому времени планируешь вернуться)") }
        return head + " Уточни: " + fields.joined(separator: "; ") + ". Пока ничего не сохранено."
    }

    /// Consume only relevant, explicit answers. No state survives an
    /// unrelated topic switch. Ambiguity asks again instead of guessing.
    mutating func advance(_ input: String, now: Date) -> Bool {
        let q = input.normalized
        if let time = Intent.capture(#"^(?:ну[, ]+|давай |примерно |около |в |к |начало в )*("# + Self.times + #")[.!?]?$"#, q)?.first,
           let hhmm = Self.clock(time), let at = Intent.due(Planner.dateLabel(day) + " " + hhmm, now: now), at > now {
            if start == nil { start = at; return true }
            if duration != nil, inbound == nil, let start {
                let back = Int(at.timeIntervalSince(start) / 60) - (duration ?? 0)
                guard (0...180).contains(back) else { return true }
                inbound = back; return true
            }
            return true
        }
        if start == nil {
            if let time = Intent.capture(#"\b(?:в|начало в|начинается в)\s+("# + Self.times + ")", q)?.first,
               let hhmm = Self.clock(time), let at = Intent.due(Planner.dateLabel(day) + " " + hhmm, now: now), at > now {
                start = at; return true
            }
            return false
        }
        var matched = false
        func get(_ pattern: String, clockDuration: Bool = false) -> Int? {
            guard let c = Intent.capture(pattern + "("+Self.amount+")", q)?.first else { return nil }
            return Self.minutes(c, clockMeansDuration: clockDuration)
        }
        // Separate direction markers. Restrict each extraction to its own
        // clause, so duration cannot be mistaken for return travel.
        if let n = get(#"\b(?:туда и обратно|в обе стороны|в каждую сторону)(?:\s+по)?[^.,;!?]{0,20}? "#), (0...180).contains(n) {
            outbound = n; inbound = n; matched = true
        }
        if let n = get(#"\b(?:дорога туда|туда|до (?:зала|места|офиса|клуба|школы|университета)|добира\w*)[^.,;!?]{0,55}?"#), (0...180).contains(n) {
            outbound = n; matched = true
        }
        if let n = get(#"\b(?:дорога обратно|обратно|до дома|возвращаться)[^.,;!?]{0,40}?"#), (0...180).contains(n) {
            inbound = n; matched = true
        }
        if let n = get(#"\b(?:сама\s+)?(?:тренировк\w*|заняти\w*|встреч\w*|мероприяти\w*|событи\w*|длительност\w*|продлится|займет)[^.,;!?]{0,65}?"#, clockDuration: true),
           (5...720).contains(n) {
            duration = n; matched = true
        }
        if Intent.capture(#"\b(?:без дороги|дорога не нужна|никуда ехать не нужно)\b"#, q) != nil {
            outbound = 0; inbound = 0; matched = true
        }
        if let start, let duration, inbound == nil,
           let time = Intent.capture(#"\b(?:вернусь|возвращусь|дома(?: буду)?|давай(?: в)?|к)\s+(?:в|к)?\s*("# + Self.times + ")", q)?.first ??
                      Intent.capture(#"\b(?:в|к)\s+("# + Self.times + ")[.!? ]*(?:ладно|давай)?$", q)?.first,
           let hhmm = Self.clock(time),
           let at = Intent.due(Planner.dateLabel(day) + " " + hhmm, now: now) {
            let back = Int(at.timeIntervalSince(start) / 60) - duration
            if (0...180).contains(back) { inbound = back; matched = true }
        }
        let remaining = [duration, outbound, inbound].filter { $0 == nil }.count
        if !matched, remaining == 1, let n = Self.minutes(q) {
            if duration == nil, (5...720).contains(n) { duration = n; return true }
            if outbound == nil, (0...180).contains(n) { outbound = n; return true }
            if inbound == nil, (0...180).contains(n) { inbound = n; return true }
        }
        // A relevant but ambiguous answer keeps the draft; unrelated
        // conversation clears it.
        return matched || Intent.capture(#"\b(?:минут\w*|час\w*|дорог\w*|обратно|туда|законч\w*|вернусь|длительност\w*|начало)\b"#, q) != nil
    }

    func readyDraft() -> Draft? {
        guard let start, let duration, let outbound, let inbound else { return nil }
        var d = Draft(title, kind: .task)
        d.booking = Booking(duration, start: start, type: .fixed)
        d.booking?.travel = outbound
        d.booking?.returnTravel = inbound == outbound ? nil : inbound
        if let end = d.booking?.end {
            let depart = start.addingTimeInterval(-Double(outbound) * 60)
            let arrive = end.addingTimeInterval(Double(inbound) * 60)
            d.booking?.reason = "Весь блок " + Planner.interval(depart, arrive, showDate: true)
        }
        return d
    }
}

/// Literal owner-dictated future intention or fact. It is reported by the
/// owner, not marked verified, and never sent to a provider for extraction.
package enum NaturalFactRequest {
    private static let pattern = #"^(?:(?:ну|вот|хорошо|ладно|мэйн|давай)[,. ]+)*(?:пускай|пусть)\s+(?:это\s+)?(?:как\s+факт\s+будет|будет\s+фактом|будет\s+как\s+факт)[,: ]+(?:что\s+)?(.+)$"#
    package static func matches(_ input: String) -> Bool { Intent.capture(pattern, input) != nil }
    package static func extract(_ input: String) -> String? {
        let q = input.normalized
        guard (8...600).contains(input.count), !input.contains(where: { "\n\"«»".contains($0) }),
              Intent.capture(#"\b(?:если бы|представь|допустим|сказал[аи]?|попросил[аи]?|парол\w*|токен\w*|секрет\w*|паспорт\w*|api[- ]?ключ\w*|кредитн\w* карт\w*)\b"#, q) == nil,
              Intent.capture(#"(?:AIza|sk-|ghp_|github_pat_)[a-z0-9._-]{12,}"#, input) == nil else { return nil }
        guard let c = Intent.capture(pattern, input)?.first else { return nil }
        let text = Conversation.clean(c)
        return (8...600).contains(text.count) ? text : nil
    }
}
