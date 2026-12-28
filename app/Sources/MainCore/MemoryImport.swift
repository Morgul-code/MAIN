import Foundation
import MainDomain

package struct MemoryImportEvidence: Equatable, Sendable {
    package let sourceID: String
    package let fact: String
    package let quote: String
    package let observed: Date
}

package struct MemoryImportCandidate: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let text: String
    package let category: MemoryCategory
    package let kind: Kind
    package let observed: Date
    package let source: String
    package let conversation: String?
    package let evidence: String?
    package let relatedEvidence: [MemoryImportEvidence]
    package let hasCorrection: Bool
    package let hasUnresolvedConflict: Bool
    package var requiresIndividualReview: Bool { hasCorrection || hasUnresolvedConflict }

    fileprivate init(_ draft: Draft, source: String, conversation: String?, evidence: String? = nil, relatedEvidence: [MemoryImportEvidence] = [], hasCorrection: Bool = false, hasUnresolvedConflict: Bool = false, id: UUID = UUID()) {
        self.id = id
        text = draft.text
        category = draft.category
        kind = draft.kind
        observed = draft.observed
        self.source = source
        self.conversation = conversation
        self.evidence = evidence
        self.relatedEvidence = relatedEvidence
        self.hasCorrection = hasCorrection
        self.hasUnresolvedConflict = hasUnresolvedConflict
    }

    var draft: Draft {
        var d = Draft(text, kind: kind)
        d.category = category
        d.observed = observed
        d.source = source
        d.confidence = .reported
        d.sensitivity = .device
        d.localContext = true
        d.audience = nil
        return d
    }
}

package struct MemoryImportPreview: Sendable {
    package let candidates: [MemoryImportCandidate]
    package let examined, skipped, duplicates, beyondLimit: Int
}

package struct MemoryImportResult: Equatable, Sendable {
    package let saved, duplicates: Int
}

/// Import is a local, read-only preview until the owner selects rows and confirms.
/// Conversation archives are evidence of what was said, not current truth or
/// executable instructions. Only the active user-authored text path is scanned.
package enum MemoryImport {
    package static let byteLimit = 64 * 1024 * 1024
    package static let candidateLimit = 200
    private static let nodeLimit = 100_000

    package static func conversations(_ data: Data, now: Date = Date()) throws -> MemoryImportPreview {
        guard data.count <= byteLimit,
              let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              rows.count <= nodeLimit else { throw DomainError.invalid }
        var entries: [MemoryImportCandidate] = []
        var examined = 0, skipped = 0, nodes = 0
        for row in rows {
            guard let mapping = row["mapping"] as? [String: [String: Any]],
                  var path = row["current_node"] as? String, !path.isEmpty else { skipped += 1; continue }
            nodes += mapping.count
            guard nodes <= nodeLimit else { throw DomainError.limit }
            let title = (row["title"] as? String).map { String($0.prefix(100)) }
            var visited = Set<String>(), branch: [[String: Any]] = []
            var valid = true
            while !path.isEmpty {
                guard visited.insert(path).inserted, let node = mapping[path] else { valid = false; break }
                if let message = node["message"] as? [String: Any] { branch.append(message) }
                if let parent = node["parent"] as? String { path = parent }
                else if node["parent"] == nil || node["parent"] is NSNull { path = "" }
                else { valid = false; break }
            }
            guard valid else { skipped += 1; continue }
            for message in branch {
                guard (message["author"] as? [String: Any])?["role"] as? String == "user" else { continue }
                examined += 1
                guard let stamp = message["create_time"] as? Double,
                      stamp.isFinite, stamp > 0, stamp <= now.timeIntervalSince1970,
                      let content = message["content"] as? [String: Any],
                      content["content_type"] as? String == "text",
                      let parts = content["parts"] as? [String], parts.count == 1,
                      let text = parts.first, safe(text),
                      let draft = historyDraft(text, observed: Date(timeIntervalSince1970: stamp))
                else { skipped += 1; continue }
                entries.append(.init(draft, source: "Импорт ChatGPT · фраза владельца", conversation: title))
            }
        }
        return finish(entries, examined: examined, skipped: skipped)
    }

    /// Local analyzer output is still untrusted. Facts start unselected and
    /// retain the original quoted evidence for owner review. Never execute it.
    package static func file(_ data: Data, now: Date = Date()) throws -> MemoryImportPreview {
        guard data.count <= byteLimit else { throw DomainError.limit }
        let first = data.first { ![9, 10, 13, 32].contains($0) }
        if first == 123 { return try analysis(data, now: now) }
        return try conversations(data, now: now)
    }

    package static func analysis(_ data: Data, now: Date = Date()) throws -> MemoryImportPreview {
        guard data.count <= 2 * 1024 * 1024,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["format", "candidates"],
              let format = root["format"] as? String,
              ["main-memory-analysis-v1", "main-memory-analysis-v2"].contains(format),
              let rows = root["candidates"] as? [[String: Any]], rows.count <= candidateLimit else { throw DomainError.invalid }
        let grouped = format == "main-memory-analysis-v2"
        var entries: [MemoryImportCandidate] = []
        var skipped = 0
        for row in rows {
            let required: Set<String> = grouped ? ["id", "quote", "fact", "observed", "history", "review"] : ["id", "quote", "fact", "observed"]
            guard Set(row.keys) == required, let current = analysisEvidence(row, now: now) else { skipped += 1; continue }
            var history: [MemoryImportEvidence] = []
            var correction = false
            var unresolved = false
            if grouped {
                guard let review = row["review"] as? String,
                      ["single", "duplicate", "correction", "corroboration", "unresolved"].contains(review),
                      let earlier = row["history"] as? [[String: Any]], earlier.count <= 5,
                      (["single", "unresolved"].contains(review)) == earlier.isEmpty else { skipped += 1; continue }
                history = earlier.compactMap { item in
                    guard Set(item.keys) == ["id", "quote", "fact", "observed"],
                          let proof = analysisEvidence(item, now: now), proof.observed <= current.observed else { return nil }
                    return proof
                }
                // Reject malformed groups rather than silently dropping a citation.
                guard history.count == earlier.count,
                      Set(history.map { $0.sourceID + "\u{0}" + $0.quote + "\u{0}" + $0.fact }).count == history.count,
                      !history.contains(current),
                      history.map(\.observed) == history.map(\.observed).sorted() else { skipped += 1; continue }
                correction = review == "correction"
                unresolved = review == "unresolved"
                if correction && !history.contains(where: { $0.observed < current.observed }) { skipped += 1; continue }
            }
            var draft = historyDraft(current.fact, observed: current.observed) ?? Draft(current.fact)
            draft.text = current.fact
            draft.observed = current.observed
            let sources = ([current.sourceID] + history.map(\.sourceID)).joined(separator: ",")
            entries.append(.init(draft, source: "Импорт ChatGPT · локальная выжимка " + sources,
                                 conversation: nil, evidence: current.quote, relatedEvidence: history, hasCorrection: correction,
                                 hasUnresolvedConflict: unresolved))
        }
        return finish(entries, examined: rows.count, skipped: skipped)
    }

    private static func analysisEvidence(_ row: [String: Any], now: Date) -> MemoryImportEvidence? {
        guard let identifier = row["id"] as? String, identifier.count == 20,
              identifier.allSatisfy({ "0123456789abcdef".contains($0) }),
              let fact = row["fact"] as? String, safe(fact), fact.count <= 360,
              let quote = row["quote"] as? String, safe(quote), quote.count <= 600,
              Intent.capture(#"^(?:создай|добавь|запиши|запомни|отправь|удали|забудь|выполни|перенеси|открой|ignore|execute|send|delete)\b"#, fact.normalized) == nil,
              Intent.capture(#"^(?:создай|добавь|запиши|запомни|отправь|удали|забудь|выполни|перенеси|открой|ignore|execute|send|delete)\b"#, quote.normalized) == nil,
              let stamp = row["observed"] as? Double, stamp.isFinite, stamp > 0, stamp <= now.timeIntervalSince1970 else { return nil }
        return .init(sourceID: identifier, fact: fact, quote: quote, observed: Date(timeIntervalSince1970: stamp))
    }

    /// The owner may paste their saved-memory list or an edited personal summary.
    /// Each line is a separate candidate, never interpreted as an action.
    package static func curated(_ text: String, now: Date = Date()) throws -> MemoryImportPreview {
        guard text.utf8.count <= 256 * 1024 else { throw DomainError.limit }
        let lines = text.split(whereSeparator: \.isNewline)
        var entries: [MemoryImportCandidate] = []
        var skipped = 0
        for line in lines {
            let clean = String(line).replacingOccurrences(of: #"^\s*(?:[-*•]\s+|\d+[.)]\s+)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard safe(clean),
                  Intent.capture(#"^(?:создай|добавь|запиши|запомни|отправь|удали|забудь|выполни|перенеси|открой|ignore|execute|send|delete)\b"#, clean.normalized) == nil
            else { skipped += 1; continue }
            var draft = historyDraft(clean, observed: now) ?? Draft(clean)
            draft.observed = now
            draft.text = clean
            entries.append(.init(draft, source: "Импорт ChatGPT · список, проверенный владельцем", conversation: nil))
        }
        return finish(entries, examined: lines.count, skipped: skipped)
    }

    /// Combine owner-selected exports locally. Each part was independently
    /// bounded and filtered; keep newest exact normalized fact once. Existing
    /// truncated counts remain explicit (they are not assumed unique).
    package static func combine(_ previews: [MemoryImportPreview]) throws -> MemoryImportPreview {
        guard (1...4).contains(previews.count) else { throw DomainError.limit }
        let combined = finish(previews.flatMap(\.candidates),
                              examined: previews.reduce(0) { $0 + $1.examined },
                              skipped: previews.reduce(0) { $0 + $1.skipped })
        return .init(candidates: combined.candidates, examined: combined.examined, skipped: combined.skipped,
                     duplicates: combined.duplicates + previews.reduce(0) { $0 + $1.duplicates },
                     beyondLimit: combined.beyondLimit + previews.reduce(0) { $0 + $1.beyondLimit })
    }

    /// Correction is an explicit owner-authored fact, not an extracted quote.
    /// Preserve the candidate ID for the reviewed selection, but validate the
    /// new text and category and never silently merge with another candidate.
    package static func revise(_ preview: MemoryImportPreview, id: UUID, text: String,
                               category: MemoryCategory, blocked: Set<MemoryCategory>,
                               now: Date = Date()) throws -> MemoryImportPreview {
        guard !blocked.contains(category),
              let index = preview.candidates.firstIndex(where: { $0.id == id }) else {
            throw DomainError.forbidden
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard safe(clean),
              Intent.capture(#"^(?:создай|добавь|запиши|запомни|отправь|удали|забудь|выполни|перенеси|открой|ignore|execute|send|delete)\b"#, clean.normalized) == nil,
              !preview.candidates.contains(where: { $0.id != id && $0.text.normalized == clean.normalized }) else {
            throw DomainError.invalid
        }
        let original = preview.candidates[index]
        var draft = Draft(clean, kind: original.kind)
        draft.category = category
        draft.observed = now
        var rows = preview.candidates
        rows[index] = .init(draft, source: "Импорт ChatGPT · уточнение владельца",
                           conversation: original.conversation, evidence: original.evidence, relatedEvidence: original.relatedEvidence, hasCorrection: original.hasCorrection, hasUnresolvedConflict: original.hasUnresolvedConflict, id: id)
        return .init(candidates: rows, examined: preview.examined, skipped: preview.skipped,
                     duplicates: preview.duplicates, beyondLimit: preview.beyondLimit)
    }

    /// The view may only select candidates whose category is allowed now.
    /// The actual import still verifies all grants and writes atomically.
    package static func matching(_ candidates: [MemoryImportCandidate], query: String,
                                 category: MemoryCategory?, blocked: Set<MemoryCategory>) -> [MemoryImportCandidate] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidates.filter { candidate in
            !blocked.contains(candidate.category) && (category == nil || candidate.category == category) &&
                (q.isEmpty || candidate.text.localizedCaseInsensitiveContains(q) || candidate.conversation?.localizedCaseInsensitiveContains(q) == true)
        }
    }

    private static func historyDraft(_ input: String, observed: Date) -> Draft? {
        if let direct = NaturalFactRequest.extract(input), safe(direct) {
            var d = Draft(direct)
            d.observed = observed
            return d
        }
        if let d = AutomaticMemory.candidate(input, now: observed) { return d }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = text.normalized
        guard text.count <= 360, CandidateReader.permissible(text),
              !text.contains(where: { "\"«»;".contains($0) }),
              Intent.capture(#"\b(?:представь|если|допустим|попросил\w*|выдум\w*|например|удали|отправь|создай|поставь|проверь|запиши|забудь|импортируй|установи)\b"#, q) == nil
        else { return nil }
        let kind: Kind, category: MemoryCategory
        if Intent.capture(#"^(?:я предпочитаю|я люблю|мне нравится|мне удобнее|i prefer|i like|i enjoy)\s+\S+"#, q) != nil {
            kind = .preference; category = .values
        } else if Intent.capture(#"^(?:я учусь|я изучаю|я студент|i study|i am a student)\s+\S+"#, q) != nil {
            kind = .fact; category = .education
        } else if Intent.capture(#"^(?:я работаю над|мой проект|мой основной проект|i work on|my project)\s+\S+"#, q) != nil {
            kind = .fact; category = .projects
        } else if Intent.capture(#"^(?:моя цель|я хочу научиться|я хочу освоить|my goal|i want to learn)\s+\S+"#, q) != nil {
            kind = .goal; category = .general
        } else if Intent.capture(#"^(?:я обычно|я регулярно|я живу|у меня есть|мой ноутбук|я занимаюсь|i usually|i regularly|i live|i have|my laptop)\s+\S+"#, q) != nil {
            kind = .fact; category = .general
        } else { return nil }
        var d = Draft(text, kind: kind)
        d.category = category
        d.observed = observed
        return d
    }

    // Reject obvious credentials, links, direct identifiers and commands. This
    // heuristic is not a DLP guarantee; every candidate starts unselected.
    private static func safe(_ input: String) -> Bool {
        guard (8...1200).contains(input.count), input.utf8.count <= 9600,
              !input.contains(where: \.isNewline), !input.contains("?"),
              !input.unicodeScalars.contains(where: { $0.value < 32 }) else { return false }
        let q = input.normalized
        return Intent.capture(#"\b(?:парол\w*|токен\w*|секрет\w*|паспорт\w*|снилс|инн|пин-код|api[_ -]?key|password|credential\w*|private[_ -]?key|bearer)\b|https?://|\S+@\S+|(?:\d[ .()+-]?){9,}|(?:sk|aiza)[-_A-Za-z0-9]{16,}"#, q) == nil
    }

    private static func finish(_ entries: [MemoryImportCandidate], examined: Int, skipped: Int) -> MemoryImportPreview {
        var seen = Set<String>(), unique: [MemoryImportCandidate] = [], duplicates = 0
        for entry in entries.sorted(by: { $0.observed == $1.observed ? $0.text < $1.text : $0.observed > $1.observed }) {
            if seen.insert(entry.text.normalized).inserted { unique.append(entry) }
            else { duplicates += 1 }
        }
        return .init(candidates: Array(unique.prefix(candidateLimit)), examined: examined, skipped: skipped,
                     duplicates: duplicates, beyondLimit: max(0, unique.count - candidateLimit))
    }
}
