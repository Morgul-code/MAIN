import Foundation

/// The only service operations available to the first read bridge. A model
/// cannot supply a URL, query, action name, ID, credential or arbitrary write.
package enum AgentServiceSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case gmail = "Gmail"
    case todoist = "Todoist"
    case calendar = "Календарь"
    package var id: String { rawValue }
    package var scope: String {
        switch self {
        case .gmail: "До 10 писем из входящих: отправитель, тема, дата, непрочитанные. Без тела письма."
        case .todoist: "Только задачи на сегодня и просроченные. До 20 строк результата."
        case .calendar: "Сегодня и следующие 7 дней, только выбранные системные календари. До 20 строк."
        }
    }
}

package struct AgentServiceReadRequest: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let source: AgentServiceSource
    package let explicitOwnerCommand: Bool
    package init(source: AgentServiceSource) { self.source = source; explicitOwnerCommand = false }
    private init(ownerCommand source: AgentServiceSource) { self.source = source; explicitOwnerCommand = true }

    /// Exact, complete owner commands; never parse model/service text, fuzzy
    /// matched clauses, quoted examples, arbitrary filters or write verbs.
    package static func parse(_ input: String) -> Self? {
        guard input.utf8.count <= 200, !input.contains(where: \.isNewline) else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let q = text.hasSuffix("?") || text.hasSuffix(".") ? String(text.dropLast()) : text
        let gmail: Set<String> = ["/gmail", "покажи входящие письма", "покажи входящие gmail",
                                  "прочитай входящие gmail", "прочитай входящие письма",
                                  "проверь входящие письма", "что во входящих gmail", "что во входящих"]
        let todoist: Set<String> = ["/todoist", "/тудуист", "покажи задачи todoist", "покажи задачи из todoist",
                                    "проверь todoist", "прочитай задачи todoist", "что у меня в todoist",
                                    "какие задачи на сегодня в todoist", "какие задачи сегодня в todoist",
                                    "покажи просроченные и сегодняшние задачи todoist"]
        let calendar: Set<String> = ["/calendar", "/календари", "покажи события календаря",
                                     "покажи события из календаря", "покажи календарь на неделю",
                                     "какие события в календаре на неделю", "прочитай календарь",
                                     "проверь календарь на неделю"]
        if gmail.contains(q) { return .init(ownerCommand: .gmail) }
        if todoist.contains(q) { return .init(ownerCommand: .todoist) }
        if calendar.contains(q) { return .init(ownerCommand: .calendar) }
        return nil
    }
}
