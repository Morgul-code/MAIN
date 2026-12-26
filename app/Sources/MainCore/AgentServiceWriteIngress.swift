import Foundation

/// Reserve potentially malformed completion commands for local handling.
/// This is not authorization and never grants or selects a task.
package enum AgentServiceWriteIngress {
    package static func matchesCompletion(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = #"(?:todoist|to[- ]doist|тудуист|тодоист)"#
        let action = #"(?:заверш\p{L}*|закро\p{L}*|закры\p{L}*|отмет\p{L}*|выполн\p{L}*|complete|close|finish)"#
        let lead = #"^(?:(?:мэйн|main|пожалуйста|ну|давай|слушай)[,!. ]+)*"#
        return text.range(of: service, options: [.regularExpression, .caseInsensitive]) != nil &&
            text.range(of: lead + action + #"\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
