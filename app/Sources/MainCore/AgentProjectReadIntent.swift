import Foundation

/// User-selected, quoted project identity; never a model-generated selector.
/// Exact title matching prevents disclosing neighboring project contents.
package enum AgentProjectReadIntent {
    private static let lead = #"(?i)^\s*(?:покажи|прочитай|посмотри|разбери|проанализируй)\s+проект\s+"#
    package static func matches(_ text: String) -> Bool {
        text.range(of: lead, options: .regularExpression) != nil
    }
    package static func title(_ text: String) -> String? {
        guard text.utf8.count <= 1600,
              let leadRange = text.range(of: lead, options: .regularExpression) else { return nil }
        let remainder = String(text[leadRange.upperBound...])
        let pattern = #"^(?:«([^«»\n]{2,80})»|"([^"\n]{2,80})")\s*[.!?]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: remainder, range: NSRange(remainder.startIndex..., in: remainder)),
              let range = Range(match.range(at: 1), in: remainder) ?? Range(match.range(at: 2), in: remainder) else { return nil }
        let value = String(remainder[range])
        guard value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !AgentMissionModelContract.suspect(value) else { return nil }
        return value
    }

    /// Show titles and step completion only after a unique exact case-insensitive
    /// match. Files, decision bodies, goal text, and unrelated projects stay out.
    package static func projection(title: String, projects: [ProjectItem]) -> [String]? {
        let matches = projects.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
        guard matches.count == 1, let project = matches.first,
              !AgentMissionModelContract.suspect(project.title) else { return nil }
        let available = project.steps.filter { !AgentMissionModelContract.suspect($0.title) }
        let sorted = available.filter { !$0.done } + available.filter(\.done)
        var lines = ["Проект: " + project.title + " · " + project.status.rawValue,
                     "Шаги: " + String(project.steps.filter(\.done).count) + "/" + String(project.steps.count) + "; показано " + String(min(sorted.count, 6))]
        lines += sorted.prefix(6).map { ($0.done ? "✓ " : "○ ") + $0.title }
        return lines
    }
}
