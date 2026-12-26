import Foundation

/// Only an owner-authored, explicit one-task command addressed to Todoist can
/// reach the write gateway. No model-generated tool calls or implicit dates.
package enum TodoistCommand {
    private static let destination = #"(?:в|во)\s+(?:todoist|to-doist|тудуист|тодоист)"#
    private static let action = #"(?:добавь|создай|запиши|поставь)\s+"#
    private static let task = #"(?:новую\s+)?задачу"#
    private static let prefix = #"^(?:(?:так|ну|вот|давай|окей|слушай|мэйн|пожалуйста)[,!. ]+)*"#

    private static func groups(_ pattern: String, _ input: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input))
        else { return nil }
        return (1..<match.numberOfRanges).map {
            guard let range = Range(match.range(at: $0), in: input) else { return "" }
            return String(input[range])
        }
    }

    /// Reserve even a malformed attempted write locally rather than accidentally
    /// sending it to the selected external model or copying it to MAIN instead.
    package static func matches(_ source: String) -> Bool {
        groups(#"\b"# + destination + #"\b"#, source) != nil &&
        groups(#"\b(?:добав\w*|созда\w*|запиш\w*|записа\w*|постав\w*|перенес\w*|перенос\w*|измени\w*|удал\w*|заверш\w*)\b"#, source) != nil
    }

    package static func title(_ source: String) -> String? {
        guard matches(source), (8...240).contains(source.count),
              !source.contains(where: \.isNewline), !source.contains(where: { "?;\"«»“”`".contains($0) }),
              groups(#"\b(?:если|может быть|возможно|наверное|попросил\w*|сказал\w*|не (?:надо|нужно|записывай|добавляй|создавай)|и (?:добавь|создай|запиши|удали|отправь|поставь))\b"#, source) == nil
        else { return nil }
        let q = source.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:!")))
        let patterns = [
            prefix + action + task + #"\s+"# + destination + #"[: ,]+(.+)$"#,
            prefix + action + destination + #"\s+"# + task + #"[: ,]+(.+)$"#,
            prefix + action + task + #"[: ,]+(.+?)\s+"# + destination + "$"
        ]
        for pattern in patterns {
            if let raw = groups(pattern, q)?.first {
                let content = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if validTitle(content) { return content }
            }
        }
        return nil
    }

    // Only literal content, no implicit @labels in Todoist, credentials,
    // paths, URLs, attachments, date/deadline expressions, or multiple actions.
    static func validTitle(_ title: String) -> Bool {
        (1...180).contains(title.count) && title.utf8.count <= 1440 &&
        !title.contains(where: \.isNewline) &&
        !title.unicodeScalars.contains { $0.value < 32 || (127...159).contains($0.value) } &&
        !title.contains(where: { "@?;\"«»“”`[]<>#".contains($0) }) &&
        groups(#"\b(?:сегодня|завтра|послезавтра|вчера|в понедельник|во вторник|в среду|в четверг|в пятницу|в субботу|в воскресенье|ежедневно|каждый|каждую|срок|дедлайн|пароль|password|токен|token|секрет|secret|api[-_ ]?ключ|api[-_ ]?key|authorization|bearer)\b|\d{1,2}:\d{2}|\d{4}-\d{2}-\d{2}|\d{1,2}\.\d{1,2}|https?://|file:|/Users/|~/|[a-z0-9._-]{20,}|\b(?:в|во)\s+(?:todoist|to-doist|тудуист|тодоист)\b"#, title) == nil &&
        title == title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
