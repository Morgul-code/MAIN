import Foundation

/// Reserve only explicit work requests, not ordinary conversation mentioning
/// the assistant. The goal stays on Mac even when the selected chat is cloud.
package struct AgentChatCommand: Equatable, Sendable {
    package let goal: String
    package let executeRequested: Bool

    private static let explicit = #"(?i)^\s*(?:/автопилот|/agentloop|автопилот|агент\s+мэйн)(?:\b|$)[\s:,-]*"#
    private static let natural = #"(?i)^\s*(?:(?:мэйн|main)[, ]+)?(?:спланируй(?:\s+мне)?\s+(?:мой\s+)?(?:день|неделю)(?:\b|$)|(?:проверь|посмотри|разбери|проанализируй)\s+(?:(?:мои|мой|текущие|текущий)\s+)?(?:задачи|дела|проекты|план|память|почту|входящие|gmail|todoist|календарь)\b[^\n]{0,180}\b(?:и|затем)\s+(?:составь|предложи|спланируй|объясни|выдели|расставь|создай|добавь)\b|(?:учти|используй)\s+(?:мою\s+)?память\b[^\n]{0,180}\b(?:и|затем)\s+(?:составь|предложи|спланируй|создай|добавь)\b)"#

    package var requestedServices: Set<String> {
        var result = Set<String>()
        let sources = [
            ("gmail", #"(?i)\b(?:gmail|почт[ауеы]|входящ\w* письм\w*)\b"#),
            ("todoist", #"(?i)\b(?:todoist|to-doist|тудуист|тодоист)\b"#),
            ("calendar", #"(?i)\b(?:calendar|календар[ьяеюём])\b"#)
        ]
        for (name, pattern) in sources where goal.range(of: pattern, options: .regularExpression) != nil { result.insert(name) }
        return result
    }

    package var wantsServiceRead: Bool {
        goal.range(of: #"(?i)\b(?:покажи|прочитай|проверь|посмотри|разбери|проанализируй|спланируй|составь|учти|используй|найди|узнай|что|какие|сколько)\b"#, options: .regularExpression) != nil
    }

    package var explicitlyLocalWrite: Bool {
        goal.range(of: #"(?i)\b(?:локальн\w*|на\s+mac|на\s+маке|в\s+main|в\s+мэйне)\b"#, options: .regularExpression) != nil
    }

    package static func matches(_ text: String) -> Bool {
        text.range(of: explicit, options: .regularExpression) != nil ||
        text.range(of: natural, options: .regularExpression) != nil
    }

    package static func parse(_ text: String, armed: Bool = false) -> Self? {
        guard (armed || matches(text)), text.utf8.count <= 8_000 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.range(of: explicit, options: .regularExpression)
        let raw = prefix.map { String(trimmed[$0.upperBound...]) } ?? trimmed
        let goal = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...1200).contains(goal.count), !AgentMissionModelContract.suspect(goal),
              !goal.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }) else { return nil }
        // Explicit create verbs alone are not blanket consent. The loop
        // separately checks literal exact owner action + stored write opt-in.
        let execute = goal.range(of: #"(?i)\b(?:создай|добавь|запиши|выполни)\b"#, options: .regularExpression) != nil
        return .init(goal: goal, executeRequested: execute)
    }
}
