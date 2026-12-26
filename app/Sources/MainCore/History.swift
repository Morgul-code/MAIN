import Foundation
import MainDomain

package struct SavedDialogue: Codable, Identifiable, Equatable, Sendable {
    package struct Pair: Identifiable, Codable, Equatable, Sendable {
        package let id: UUID
        package let question, answer: String
    }
    package let id: UUID
    package let saved: Date
    package let messages: [Pair]
    let mode: String
    let audience: String?
    package var expires: Date { saved.addingTimeInterval(30 * 86400) }

    @MainActor package static func eligible(_ dialogue: Dialogue, confidential: Bool) -> [Pair] {
        guard !confidential, dialogue.provider.capabilities.mode != .demo, dialogue.provider.capabilities.mode != .gemini, !dialogue.streaming else { return [] }
        return dialogue.exchanges.suffix(40).compactMap { exchange in
            guard exchange.state == .complete, exchange.contextCount == 0, !exchange.localOperation,
                  exchange.registration == dialogue.registration, exchange.session == dialogue.session,
                  exchange.prompt.utf8.count + exchange.answer.utf8.count < 64_000 else { return nil }
            return Pair(id: exchange.id, question: exchange.prompt, answer: exchange.answer)
        }
    }

    @MainActor init(dialogue: Dialogue, confidential: Bool, now: Date) throws {
        let eligible = Self.eligible(dialogue, confidential: confidential)
        let route = dialogue.provider.capabilities.mode
        let identity = (dialogue.provider as? PlanProvider)?.audience
        guard !eligible.isEmpty, route != .cloud || identity != nil else { throw DomainError.forbidden }
        id = UUID()
        saved = now
        messages = eligible
        mode = route.rawValue
        audience = identity
    }
}
