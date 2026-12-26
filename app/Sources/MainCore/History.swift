import Foundation
import MainDomain

package struct SavedDialogue: Codable, Identifiable, Equatable, Sendable {
    package struct Pair: Identifiable, Codable, Equatable, Sendable {
        package let id: UUID
        package let question, answer: String
        package var files: [Attachment]?
        package var localOnly: Bool?
        package var modelLabel: String?
    }
    package let id: UUID
    package let saved: Date
    package let messages: [Pair]
    let mode: String
    let audience: String?
    package private(set) var title: String?
    package var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return String((messages.first?.question ?? "Диалог").prefix(80))
    }
    package func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || displayTitle.localizedCaseInsensitiveContains(q) ||
            messages.contains { $0.question.localizedCaseInsensitiveContains(q) || $0.answer.localizedCaseInsensitiveContains(q) }
    }
    func renamed(_ name: String) throws -> Self {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(clean.count), !clean.contains(where: \.isNewline) else { throw DomainError.invalid }
        var copy = self
        copy.title = clean
        return copy
    }
    func sameText(as other: Self) -> Bool {
        mode == other.mode && audience == other.audience && messages.count == other.messages.count &&
            zip(messages, other.messages).allSatisfy { a, b in a.question == b.question && a.answer == b.answer && a.files == b.files && a.localOnly == b.localOnly && a.modelLabel == b.modelLabel }
    }
    package var expires: Date { saved.addingTimeInterval(30 * 86400) }

    @MainActor package static func eligible(_ dialogue: Dialogue, confidential: Bool) -> [Pair] {
        guard !confidential, dialogue.provider.capabilities.mode != .demo, !dialogue.streaming else { return [] }
        let pairs: [Pair] = dialogue.exchanges.compactMap { exchange in
            guard exchange.state == .complete, exchange.contextCount == 0, !exchange.localOperation,
                  exchange.registration == dialogue.registration, exchange.session == dialogue.session,
                  exchange.prompt.utf8.count + exchange.answer.utf8.count < 64_000 else { return nil }
            return Pair(id: exchange.id, question: exchange.prompt, answer: exchange.answer,
                        files: exchange.attachments.isEmpty ? nil : exchange.attachments.map(\.archived), modelLabel: exchange.modelLabel)
        }
        return Array(pairs.suffix(40))
    }

    // Actual new task receipts can appear in the encrypted chat archive,
    // but as display-only history. Memory/retrieval answers and private turns
    // are still excluded; no forged receipt or hidden context is replayed.
    @MainActor package static func stored(_ dialogue: Dialogue, confidential: Bool) -> [Pair] {
        guard !confidential, dialogue.provider.capabilities.mode != .demo, !dialogue.streaming else { return [] }
        let ordinary = Dictionary(uniqueKeysWithValues: eligible(dialogue, confidential: false).map { ($0.id, $0) })
        let pairs: [Pair] = dialogue.exchanges.compactMap { exchange in
            if let pair = ordinary[exchange.id] { return pair }
            guard exchange.localOperation, exchange.contextCount == 0, exchange.attachments.isEmpty,
                  exchange.state == .complete,
                  (exchange.archivedLocalOnly || (exchange.receipt?.verb == .createTask && exchange.receipt?.delivery != .queued)),
                  exchange.registration == dialogue.registration, exchange.session == dialogue.session,
                  exchange.prompt.utf8.count + exchange.answer.utf8.count < 64_000
            else { return nil }
            return Pair(id: exchange.id, question: exchange.prompt, answer: exchange.answer, localOnly: true)
        }
        return Array(pairs.suffix(40))
    }

    @MainActor init(dialogue: Dialogue, confidential: Bool, now: Date, id: UUID = UUID(), title: String? = nil) throws {
        let eligible = Self.stored(dialogue, confidential: confidential)
        let route = dialogue.provider.capabilities.mode
        let identity = (dialogue.provider as? PlanProvider)?.audience
        guard !eligible.isEmpty, route != .cloud || identity != nil else { throw DomainError.forbidden }
        self.id = id
        saved = now
        messages = eligible
        mode = route.rawValue
        audience = identity
        self.title = title
    }
}
