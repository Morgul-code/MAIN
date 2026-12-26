import Foundation

/// A one-shot local proposal only. No EventKit access, provider invocation,
/// task persistence or implied destination calendar in this parser.
package struct CalendarChatRequest: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let title: String
    package let start: Date
    package let end: Date
    package let timeZone: String

    package static let example = "Добавь в календарь: тренировка, завтра в 18:30, 60 минут"
    package static let instruction = "Укажите одно событие, дату, время и длительность 5–720 минут. Например: «" + example + "». Время — местное на Mac. Выбор календаря и подтверждение будут отдельными; ничего пока не записано."
    private static let prefix = #"^(?:(?:мэйн|мейн|пожалуйста)[, ]+)*(?:добавь|запиши|внеси|создай|поставь)\s+(?:событие\s+)?(?:в\s+(?:мой\s+)?календарь|в\s+календаре)\b"#

    private static func captures(_ pattern: String, _ input: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: input).map { String(input[$0]) } }
    }

    /// Reserve even incomplete commands to keep them out of provider paths.
    package static func matches(_ raw: String) -> Bool {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return captures(prefix, input) != nil || captures(#"^(?:(?:мэйн|мейн|пожалуйста)[, ]+)*(?:добавь|запиши|внеси|создай|поставь)\s+[^\n]{0,180}?\bв\s+(?:мой\s+)?(?:календарь|гугл[- ]календарь|google calendar|календаре)\b"#, input) != nil
    }

    package static func parse(_ raw: String, now: Date = Date(), calendar inputCalendar: Calendar = .current) -> Self? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...500).contains(input.count),
              !input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              captures(#"(?:AIza|sk-|ghp_|github_pat_)[a-z0-9._-]{12,}"#, input) == nil,
              let fields = captures(prefix + #"\s*[:：]?\s*(.{1,180}?)\s*(?:,\s*|\s+)(сегодня|завтра|послезавтра|[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{2}\.[0-9]{2}\.[0-9]{4})\s+в\s+([0-9]{1,2}):([0-9]{2})\s*(?:,\s*|\s+)([0-9]{1,3})\s+минут(?:а|ы|у)?[.!]?$"#, input),
              fields.count == 5, let hour = Int(fields[2]), let minute = Int(fields[3]), let duration = Int(fields[4]),
              (0...23).contains(hour), (0...59).contains(minute), (5...720).contains(duration),
              now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = inputCalendar.timeZone
        let token = fields[1].lowercased()
        let day: Date
        if let offset = ["сегодня": 0, "завтра": 1, "послезавтра": 2][token] {
            guard let found = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return nil }
            day = found
        } else {
            let parts = token.split(whereSeparator: { $0 == "." || $0 == "-" }).compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let y = token.contains("-") ? parts[0] : parts[2], m = parts[1]
            let d = token.contains("-") ? parts[2] : parts[0]
            guard (1970...2199).contains(y), (1...12).contains(m), (1...31).contains(d),
                  let found = calendar.date(from: DateComponents(year: y, month: m, day: d)),
                  calendar.component(.year, from: found) == y, calendar.component(.month, from: found) == m,
                  calendar.component(.day, from: found) == d else { return nil }
            day = calendar.startOfDay(for: found)
        }
        let clock = DateComponents(hour: hour, minute: minute, second: 0)
        let previous = day.addingTimeInterval(-1)
        // DST gaps or ambiguous repeated hours must be decided in the manual
        // form rather than silently shifted/chosen by Calendar.
        guard let start = calendar.nextDate(after: previous, matching: clock, matchingPolicy: .strict, repeatedTimePolicy: .first),
              let last = calendar.nextDate(after: previous, matching: clock, matchingPolicy: .strict, repeatedTimePolicy: .last),
              start == last, calendar.isDate(start, inSameDayAs: day), start >= now else { return nil }
        let end = start.addingTimeInterval(Double(duration) * 60)
        guard let checked = CalendarCreateDraft(calendarID: "preview", title: fields[0], start: start, end: end, now: now)
        else { return nil }
        return .init(title: checked.title, start: start, end: end, timeZone: calendar.timeZone.identifier)
    }
}
