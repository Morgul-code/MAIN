import Foundation

/// User-selected, quoted project identity; never a model-generated selector.
/// Exact title matching prevents disclosing neighboring project contents.
package enum AgentProjectReadIntent {
    package struct FileSelection: Equatable, Sendable {
        package let project: String
        package let name: String
        package let page: Int
    }
    private static let fileLead = #"(?i)^\s*(?:покажи|прочитай|посмотри|разбери|проанализируй)\s+файл\s+"#
    package static func matchesFile(_ text: String) -> Bool {
        text.range(of: fileLead, options: .regularExpression) != nil
    }
    /// Exact imported text-copy name only, not a filesystem path. Page numbers
    /// are owner literals; no model-supplied path, offset or identifier.
    package static func file(_ text: String) -> FileSelection? {
        guard text.utf8.count <= 2000, let leadRange = text.range(of: fileLead, options: .regularExpression) else { return nil }
        let rest = String(text[leadRange.upperBound...])
        let pattern = #"(?i)^«([^«»\n]{2,150})»\s+(?:в проекте|проекта)\s+«([^«»\n]{2,80})»(?:\s+страница\s+([1-9][0-9]{0,2}))?\s*[.!?]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let nr = Range(match.range(at: 1), in: rest), let pr = Range(match.range(at: 2), in: rest) else { return nil }
        let name = String(rest[nr]), project = String(rest[pr])
        let page = Range(match.range(at: 3), in: rest).flatMap { Int(rest[$0]) } ?? 1
        guard ProjectTextCopy.acceptsName(name), ProjectBoard.singleLine(project, limit: 80), project == project.trimmingCharacters(in: .whitespacesAndNewlines),
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !AgentMissionModelContract.suspect(name + " " + project) else { return nil }
        return .init(project: project, name: name, page: page)
    }

    /// The stored copy is explicitly imported by the owner. Never open a live
    /// path, never read another copy, never expose an unbounded file. Six small
    /// chunks preserve ordering and line numbers. Refuse suspicious content.
    package static func fileProjection(_ selection: FileSelection, projects: [ProjectItem]) -> [String]? {
        let matches = projects.filter { $0.title.caseInsensitiveCompare(selection.project) == .orderedSame }
        guard matches.count == 1, let project = matches.first else { return nil }
        let files = project.files.filter { $0.name.caseInsensitiveCompare(selection.name) == .orderedSame }
        guard files.count == 1, let file = files.first,
              ProjectTextCopy.acceptsText(file.text), !AgentMissionModelContract.suspect(file.text) else { return nil }
        // Normalize tabs/CRLF for the local JSON tool contract. Whitespace is
        // otherwise preserved. Chunk by characters, not byte offsets.
        let text = file.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\t", with: "    ")
        var chunks: [String] = []
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if line.isEmpty { continue }
            var part = line[...]
            var sub = 1
            while !part.isEmpty {
                let piece = part.prefix(180)
                chunks.append("L" + String(index + 1) + "." + String(sub) + ": " + piece)
                part = part.dropFirst(piece.count)
                sub += 1
            }
        }
        let pageCount = max(1, (chunks.count + 5) / 6)
        guard (1...pageCount).contains(selection.page) else { return nil }
        let page = chunks.dropFirst((selection.page - 1) * 6).prefix(6)
        return ["Импортированная копия: " + file.name,
                "Страница " + String(selection.page) + "/" + String(pageCount) + ". Не живой файл; только выбранный фрагмент."] + Array(page)
    }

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
