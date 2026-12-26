import Foundation
import MainDomain

package enum ChatHistoryCommand: Equatable, Sendable {
    case status, copy
    package static func match(_ input: String) -> Self? {
        let q = Conversation.clean(input).normalized
        guard !input.contains(where: { "\n\"«»“”`".contains($0) }) else { return nil }
        if Intent.capture(#"^(?:(?:так|ну|давай|пожалуйста|мэйн)[, ]+)*(?:скопируй|скопировать)(?: мне)? (?:весь |полный )?(?:текущий |этот |наш )?(?:чат|диалог|разговор|переписку)$"#, q) != nil { return .copy }
        if Intent.capture(#"\b(?:почему (?:этот |текущий |наш )?чат не (?:сохраняется|сохранился|появился|видно)|почему (?:его|чат) (?:слева |в истории )?не видно|сохраняется ли (?:этот |текущий |наш )?чат|где (?:этот |текущий |наш )?чат в истории)\b"#, q) != nil { return .status }
        return nil
    }
}
