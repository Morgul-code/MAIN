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
    package private(set) var messages: [Pair]
    let mode: String
    let audience: String?
    private let routerModelID: String?
    package private(set) var title: String?
    /// Old OpenRouter archives had only per-message model labels. Infer a
    /// model only if EVERY ordinary row identifies the same valid free ID.
    /// Ambiguous legacy history remains viewable, never replayable.
    package var boundOpenRouterModelID: String? {
        guard mode == Mode.openrouter.rawValue else { return nil }
        let ordinary = messages.filter { $0.localOnly != true }
        let labels = ordinary.compactMap(\.modelLabel)
        if let routerModelID {
            guard Dialogue.validOpenRouterArchiveModelID(routerModelID),
                  labels.count == ordinary.count, labels.allSatisfy({ $0 == routerModelID }) else { return nil }
            return routerModelID
        }
        guard !ordinary.isEmpty, labels.count == ordinary.count, let first = labels.first,
              Dialogue.validOpenRouterArchiveModelID(first), labels.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    @MainActor package func canResume(with dialogue: Dialogue) -> Bool {
        guard mode == dialogue.provider.capabilities.mode.rawValue, audience == dialogue.registration else { return false }
        if mode == Mode.openrouter.rawValue {
            return dialogue.registration != nil && dialogue.session != nil &&
                boundOpenRouterModelID == dialogue.provider.capabilities.model
        }
        return true
    }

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
        mode == other.mode && audience == other.audience && boundOpenRouterModelID == other.boundOpenRouterModelID && messages.count == other.messages.count &&
            zip(messages, other.messages).allSatisfy { a, b in a.question == b.question && a.answer == b.answer && a.files == b.files && a.localOnly == b.localOnly && a.modelLabel == b.modelLabel }
    }
    /// Rewriting an already-authorized encrypted archive after temporary
    /// navigation must not silently erase previously archived display-only
    /// local rows. Only the exact existing localOnly pairs survive; the RAM
    /// cache, current Dialogue and provider context never receive them.
    func preservingArchivedLocalOnly(from existing: Self) -> Self {
        guard id == existing.id, mode == existing.mode, audience == existing.audience,
              boundOpenRouterModelID == existing.boundOpenRouterModelID else { return self }
        var result = self
        var merged = messages
        func same(_ a: Pair, _ b: Pair) -> Bool {
            a.id == b.id || (a.question == b.question && a.answer == b.answer && a.files == b.files &&
                             a.localOnly == b.localOnly && a.modelLabel == b.modelLabel)
        }
        for (index, old) in existing.messages.enumerated() {
            guard old.localOnly == true, !old.question.isEmpty, !old.answer.isEmpty,
                  old.files?.isEmpty != false, old.question.utf8.count + old.answer.utf8.count < 64_000,
                  !merged.contains(where: { same($0, old) }) else { continue }
            // Anchor to the next surviving historical row; if none, insert
            // after the most recent prior anchor, before new messages.
            let after = existing.messages.dropFirst(index + 1).lazy.compactMap { later in
                merged.firstIndex(where: { same($0, later) })
            }.first
            let before = existing.messages.prefix(index).reversed().lazy.compactMap { earlier in
                merged.lastIndex(where: { same($0, earlier) })
            }.first
            merged.insert(old, at: after ?? before.map { $0 + 1 } ?? 0)
        }
        result.messages = Array(merged.suffix(40))
        return result
    }

    package var expires: Date { saved.addingTimeInterval(30 * 86400) }

    @MainActor package static func eligible(_ dialogue: Dialogue, confidential: Bool) -> [Pair] {
        guard !confidential, dialogue.provider.capabilities.mode != .demo, !dialogue.streaming,
              dialogue.provider.capabilities.mode != .openrouter || (dialogue.registration != nil && dialogue.session != nil) else { return [] }
        let pairs: [Pair] = dialogue.exchanges.compactMap { exchange in
            guard exchange.state == .complete, exchange.contextCount == 0, !exchange.localOperation,
                  exchange.registration == dialogue.registration, exchange.session == dialogue.session,
                  (dialogue.provider.capabilities.mode != .openrouter ||
                   (exchange.modelLabel == dialogue.provider.capabilities.model && exchange.attachments.isEmpty &&
                    !exchange.withheld && !Attachment.suspect(exchange.prompt) && !Attachment.suspect(exchange.answer))),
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
        guard !confidential, dialogue.provider.capabilities.mode != .demo, !dialogue.streaming,
              dialogue.provider.capabilities.mode != .openrouter || (dialogue.registration != nil && dialogue.session != nil) else { return [] }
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
        let identity = dialogue.registration
        guard !eligible.isEmpty, (route != .cloud && route != .openrouter) || identity != nil else { throw DomainError.forbidden }
        self.id = id
        saved = now
        messages = eligible
        mode = route.rawValue
        audience = identity
        if route == .openrouter {
            let model = dialogue.provider.capabilities.model
            guard Dialogue.validOpenRouterArchiveModelID(model) else { throw DomainError.forbidden }
            routerModelID = model
        } else { routerModelID = nil }
        // Freeze the first title at archive creation. Later messages, model
        // selection and the 40-row retention window must not retitle a chat.
        self.title = title ?? dialogue.automaticTitle ?? ChatTitle.fallback
    }
}
