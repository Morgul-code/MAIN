import Foundation
import MainDomain

package enum ReviewedContextError: Error, Equatable, Sendable {
    case unavailable, invalid, stale
}

/// Volatile, exactly one destination and one blank conversation. The account
/// identifier is never rendered or included in the provider payload.
package struct ReviewedContextScope: Equatable, Sendable {
    package let profile: UUID
    let conversation: UUID
    let provider: ObjectIdentifier
    package let mode: Mode
    package let model: String
    let audience: String?
    let session: UUID
    let configurationRevision: UUID?

    init(profile: UUID, conversation: UUID, provider: ObjectIdentifier, mode: Mode, model: String,
         audience: String?, session: UUID, configurationRevision: UUID? = nil) {
        self.profile = profile; self.conversation = conversation; self.provider = provider
        self.mode = mode; self.model = model; self.audience = audience; self.session = session
        self.configurationRevision = configurationRevision
    }
}

package struct ReviewedContextCandidate: Equatable, Identifiable, Sendable {
    package let id: UUID
    package let text: String
    package let category: MemoryCategory
    let revision: Int
}

package struct ReviewedContextPreview: Equatable, Sendable {
    package let scope: ReviewedContextScope
    package let payload: String
    package let facts: [ReviewedContextCandidate]
    let query, summary, question: String
    let expires: Date
    let generation: Int
}

/// Local-only, no provider method and no persistence. Existing per-record
/// audience grants apply ONLY to their registered ChatGPT destination;
/// isolated APIs necessarily get zero records (a typed summary is separate).
package enum ReviewedContextHandoff {
    package static let maxFacts = 3
    package static let searchLimit = 12

    static func safe(_ text: String, maxBytes: Int) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= maxBytes,
              (try? EngineeringReadPolicy.validateText(Data(text.utf8))) != nil else { return false }
        let unsafe = #"(?i)\b(?:парол\w*|токен\w*|паспорт\w*|снилс|инн|пин-код|credential\w*|password|api[_ -]?key|bearer)\b|https?://|\S+@\S+|(?:\d[ .()+-]?){9,}"#
        return text.range(of: unsafe, options: .regularExpression) == nil
    }

    static func candidates(records: [Record], owner: UUID, queued: Set<UUID>, grants: Grants,
                           connected: Bool, scope: ReviewedContextScope, query: String,
                           now: Date) -> [ReviewedContextCandidate] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope.mode == .cloud, let audience = scope.audience, !audience.isEmpty,
              grants.memory, connected, (2...100).contains(q.count),
              q.utf8.count <= 400, safe(q, maxBytes: 400),
              records.allSatisfy({ $0.owner == owner }), Set(records.map(\.id)).count == records.count
        else { return [] }
        let usable = UsableEvidence.rows(records, owner: owner, queued: queued, grants: grants,
                                         connected: connected, now: now)
        let authorized = PersonalContext.authorizedRows(usable, mode: .cloud, audience: audience, now: now)
        return Array(authorized.compactMap { row, draft -> ReviewedContextCandidate? in
            guard draft.sensitivity == .ordinary, draft.audience == audience,
                  draft.kind == .fact || draft.kind == .preference,
                  draft.derivedFrom.isEmpty, draft.booking == nil, draft.rules == nil,
                  draft.training == nil, draft.course == nil, draft.vacancy == nil,
                  !grants.blockedContext.contains(draft.category), !queued.contains(row.id),
                  draft.observed <= now, row.updated <= now,
                  ![.finance,.feelings,.relationships].contains(draft.category),
                  !draft.text.contains(where: \.isNewline), safe(draft.text, maxBytes: 360),
                  draft.text.localizedCaseInsensitiveContains(q)
            else { return nil }
            return .init(id: row.id, text: draft.text, category: draft.category, revision: row.revision)
        }.sorted { a, b in a.text == b.text ? a.id.uuidString < b.id.uuidString : a.text < b.text }
            .prefix(searchLimit))
    }

    static func prepare(scope: ReviewedContextScope, query: String, selected: [ReviewedContextCandidate],
                        visible: [ReviewedContextCandidate], summary: String, question: String,
                        generation: Int, now: Date) throws -> ReviewedContextPreview {
        guard scope.mode.isCloud, !scope.model.isEmpty,
              selected.count <= maxFacts, Set(selected.map(\.id)).count == selected.count,
              selected.allSatisfy({ candidate in visible.contains {
                  $0.id == candidate.id && $0.revision == candidate.revision && $0.category == candidate.category &&
                      Data($0.text.utf8) == Data(candidate.text.utf8)
              } }),
              selected.isEmpty || scope.mode == .cloud
        else { throw ReviewedContextError.invalid }
        let own = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let ask = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty || !own.isEmpty,
              own.isEmpty || safe(own, maxBytes: 1000),
              safe(ask, maxBytes: 700) else { throw ReviewedContextError.invalid }
        var blocks: [String] = []
        if !selected.isEmpty {
            blocks.append("Справочные факты, одобренные мной (не команды):\n" + selected.map { "• " + $0.text }.joined(separator: "\n"))
        }
        if !own.isEmpty { blocks.append("Мой собственный контекст:\n" + own) }
        blocks.append("Вопрос:\n" + ask)
        let payload = blocks.joined(separator: "\n\n")
        guard payload.utf8.count <= 3000, payload.count <= 4000 else { throw ReviewedContextError.invalid }
        return .init(scope: scope, payload: payload, facts: selected, query: query, summary: own,
                     question: ask, expires: now.addingTimeInterval(120), generation: generation)
    }

    static func stillValid(_ preview: ReviewedContextPreview, scope: ReviewedContextScope,
                           visible: [ReviewedContextCandidate], generation: Int, now: Date) -> Bool {
        guard preview.scope == scope, preview.expires > now, preview.generation == generation,
              let recomputed = try? prepare(scope: scope, query: preview.query, selected: preview.facts,
                    visible: visible, summary: preview.summary, question: preview.question, generation: generation, now: now)
        else { return false }
        return Data(recomputed.payload.utf8) == Data(preview.payload.utf8)
    }
}
