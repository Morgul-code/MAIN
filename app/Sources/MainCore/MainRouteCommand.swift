import Foundation

/// Explicit interface navigation only. No data leaves MAIN or changes
/// external accounts; unknown conversational mentions are not commands.
package enum MainRouteCommand: String, Sendable {
    case gmail, calendar, today, projects, automations

    package static func match(_ source: String) -> Self? {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
        switch value {
        case "/почта", "/gmail", "открой gmail", "открой почту", "покажи входящие", "покажи почту": return .gmail
        case "/календарь", "открой календарь", "покажи календарь": return .calendar
        case "/сегодня", "открой сегодня", "открой утренний брифинг", "покажи утренний брифинг", "что я пропустил": return .today
        case "/проекты", "открой проекты", "открой центр проектов": return .projects
        case "/автоматизации", "открой автоматизации", "открой планировщик автоматизаций": return .automations
        default: return nil
        }
    }
}
