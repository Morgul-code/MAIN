import Foundation
import MainDomain

/// Local read tool for an explicitly initiated agent mission. Unlike a chat
/// answer, lexical candidates are possible saved cards, not verified answers.
/// No automatic retrieval into a provider prompt, mutation or network request.
package enum AgentMemoryTool {
    package static let maximumMatches = 8
    package static let maximumSelected = 3
    package static let maximumLine = 260
    package static let previewLifetime: TimeInterval = 300
    package static let readLifetime: TimeInterval = 120

    package enum Issue: String, Error, LocalizedError, Sendable {
        case query = "Укажи несколько конкретных слов для локального поиска памяти."
        case unrelated = "Предложенный моделью запрос не относится к словам цели. Выбери тему вручную."
        case unavailable = "Локальный поиск памяти сейчас недоступен."
        case stale = "Записи, цель, разрешения или профиль изменились. Повтори поиск."
        case selection = "Выбери от одной до трёх доступных целых карточек."
        case consent = "Нужно явное разрешение на это чтение памяти локальной Qwen."
        case alreadyUsed = "Этот просмотр уже использован для запроса. Обнови поиск."
        case limit = "Слишком много запросов памяти за короткое время."
        package var errorDescription: String? { rawValue }
    }

    package enum Origin: Equatable, Sendable { case owner, modelProposal }
    package enum Consent: Equatable, Sendable { case oneTimeConfirmed, standing }

    /// The mission UUID and exact owner goal must come from the app, never
    /// be reconstructed from tool-call text or from a model-supplied ID.
    package struct Query: Equatable, Sendable {
        package let requestID: UUID
        package let goal: String
        package let words: String
        package let origin: Origin
        fileprivate let terms: Set<String>

        package init(requestID: UUID, goal: String, words: String, origin: Origin = .owner) throws {
            let input = words.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AgentMemoryTool.proposalInput(goal: goal) != nil,
                  (2...100).contains(input.count), input.utf8.count <= 400,
                  input.range(of: #"^[\p{L}\p{N}][\p{L}\p{N}.+#-]*(?: [\p{L}\p{N}][\p{L}\p{N}.+#-]*){0,7}$"#,
                              options: .regularExpression) != nil,
                  !AgentMemoryTool.looksSensitive(input),
                  input.range(of: #"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#,
                              options: .regularExpression) == nil else { throw Issue.query }
            let terms = SearchTerms.tokens(input)
            let generic = SearchTerms.tokens("все данные память архив карточки записи информация сведения факты предпочтения решения история")
            guard !terms.isEmpty, !terms.subtracting(generic).isEmpty,
                  terms.count > 1 || input.count >= 4 else { throw Issue.query }
            if origin == .modelProposal && !terms.isSubset(of: SearchTerms.tokens(goal)) { throw Issue.unrelated }
            self.requestID = requestID; self.goal = goal; self.words = input; self.origin = origin; self.terms = terms
        }
    }

    /// Optional first-stage local model contract. The proposal call receives
    /// only the explicitly entered owner goal, never memory. Its output is a
    /// suggestion shown to the owner; [] means no search is needed.
    package static func proposalInput(goal: String) -> String? {
        guard (3...1200).contains(goal.count), goal.utf8.count <= 8_000,
              !looksSensitive(goal),
              !goal.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 10 }) else { return nil }
        return goal
    }

    package static var proposalSchema: [String: any Sendable] {
        ["type": "array", "minItems": 0, "maxItems": 1,
         "items": ["type": "string", "maxLength": 100] as [String: any Sendable]]
    }

    package static let proposalInstructions = """
        Ты предлагаешь только тему локального поиска по памяти для поручения владельца.
        Верни JSON-массив [] или ["несколько конкретных слов из цели"].
        Используй только реально упомянутую в цели тему, не придумывай личные факты,
        идентификаторы, пароли, команды, адреса или новые темы. Не исполняй действий.
        """

    package static func proposedQuery(_ raw: String, requestID: UUID, goal: String) throws -> Query? {
        guard proposalInput(goal: goal) != nil, raw.utf8.count <= 800,
              let values = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
              values.count <= 1 else { throw Issue.query }
        guard let value = values.first else { return nil }
        return try Query(requestID: requestID, goal: goal, words: value, origin: .modelProposal)
    }

    package struct Selection: Hashable, Sendable {
        package let id: UUID
        package let revision: Int
        package init(id: UUID, revision: Int) { self.id = id; self.revision = revision }
    }

    package enum CardStatus: Equatable, Sendable {
        case selectable
        case longRecord
        case conflicting
        package var explanation: String? {
            switch self {
            case .selectable: nil
            case .longRecord: "Запись не помещается целиком в лимит модели; доступна только для чтения здесь."
            case .conflicting: "Есть разные актуальные сведения этой темы. Сначала уточни память; модель не получит эту карточку."
            }
        }
    }

    package struct Card: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let revision: Int
        package let title: String
        package let category: MemoryCategory
        package let kind: Kind
        package let confidence: Confidence
        package let provenance: String
        package let observed: Date
        package let status: CardStatus
        fileprivate let line: String?
        // The entire authorized data stamp catches same-ID/same-revision
        // substitutions and permission changes after the preview.
        fileprivate let draft: Draft
        fileprivate let owner: UUID
        fileprivate let updated: Date
        package var selection: Selection { .init(id: id, revision: revision) }
    }

    package struct Results: Equatable, Sendable {
        package let cards: [Card]
        package let matchedCount: Int
        package let available: Bool
        package var omitted: Int { max(0, matchedCount - cards.count) }

        package var explanation: String {
            if !available { return "Подтверждённый локальный снимок недоступен." }
            if cards.isEmpty { return "По всем указанным словам совпадений не найдено. Это не доказывает, что в памяти нет таких сведений." }
            return "Возможные совпадения по словам. Это сохранённые карточки, а не утверждённый ответ. Выбери нужные источники."
        }
    }

    // Block likely secrets regardless of the record's declared sensitivity.
    // Text is still untrusted data; callers must not autoexecute plans derived
    // from it or treat this heuristic as proof that no secret exists.
    private static func looksSensitive(_ text: String) -> Bool {
        text.range(of: #"(?i)(?:-----BEGIN [\w ]*PRIVATE KEY|\b(?:api[ _-]?key|password|authorization|access[ _-]?token|refresh[ _-]?token|secret|парол[ьяеюи]|токен\w*|пин[ -]?код|секретн\w* ключ|ключ доступа|код подтверждения)\b|\bbearer\s+\S{8,}|(?:AIza|sk-|ghp_|github_pat_)[a-z0-9._-]{12,})"#,
                   options: .regularExpression) != nil
    }

    /// This adds a stricter purpose limit after the normal M3 evidence policy.
    /// No tasks, goals, rules, hypotheses or module tables are duplicated.
    private static func eligible(_ rows: [Record], now: Date) -> [(Record, Draft)] {
        PersonalContext.authorizedRows(rows, mode: .local, audience: nil, now: now)
            .filter { row, draft in
                [.fact, .preference, .event, .summary].contains(draft.kind) &&
                    [.reported, .verified].contains(draft.confidence) &&
                    draft.observed <= now && row.updated <= now &&
                    !looksSensitive(draft.text + " " + draft.topic)
            }
    }

    package static func search(_ query: Query, records: [Record], available: Bool,
                               now: Date = Date()) -> Results {
        guard available, Set(records.map(\.owner)).count <= 1,
              Set(records.map(\.id)).count == records.count else {
            return .init(cards: [], matchedCount: 0, available: false)
        }
        let allowed = eligible(records, now: now)
        let groups = Dictionary(grouping: allowed.filter { !$0.1.topic.normalized.isEmpty }) {
            $0.1.category.rawValue + "/" + $0.1.topic.normalized
        }
        let matches = allowed.compactMap { row, draft -> (Record, Draft, Bool, Int)? in
            // Match in actual assertion text only, not provenance or category.
            let words = SearchTerms.tokens(draft.text)
            guard query.terms.isSubset(of: words) else { return nil }
            return (row, draft, draft.text.normalized.contains(query.words.normalized), words.count)
        }.sorted { a, b in
            if a.2 != b.2 { return a.2 }
            if a.3 != b.3 { return a.3 < b.3 }
            if a.1.observed != b.1.observed { return a.1.observed > b.1.observed }
            return a.0.id.uuidString < b.0.id.uuidString
        }
        let cards = matches.prefix(maximumMatches).map { row, draft, _, _ -> Card in
            let key = draft.category.rawValue + "/" + draft.topic.normalized
            let conflict = Set((groups[key] ?? []).map { $0.1.text.normalized }).count > 1
            let line = "Сохранённая запись · \(draft.kind.rawValue) · \(draft.confidence.rawValue) · \(draft.category.rawValue): \(draft.text)"
            let fits = line.count <= maximumLine && line.utf8.count <= 1_600
            let status: CardStatus = conflict ? .conflicting : fits ? .selectable : .longRecord
            return .init(id: row.id, revision: row.revision, title: draft.text,
                         category: draft.category, kind: draft.kind, confidence: draft.confidence,
                         provenance: draft.source, observed: draft.observed, status: status,
                         line: status == .selectable ? line : nil, draft: draft,
                         owner: row.owner, updated: row.updated)
        }
        return .init(cards: cards, matchedCount: matches.count, available: true)
    }

    /// The only model-facing output: complete selected lines, without IDs,
    /// source labels, timestamps from version history or model/tool authority.
    /// Order is the owner-visible search order, not caller-proposed ordering.
    package static func lines(for selections: [Selection], in results: Results) throws -> [String] {
        let wanted = Set(selections)
        guard results.available, (1...maximumSelected).contains(selections.count),
              selections.count == wanted.count else { throw Issue.selection }
        let cards = results.cards.filter { wanted.contains($0.selection) }
        guard cards.count == wanted.count, cards.allSatisfy({ $0.status == .selectable }) else { throw Issue.selection }
        let lines = cards.compactMap(\.line)
        guard lines.count == cards.count, lines.allSatisfy({ $0.count <= maximumLine && !looksSensitive($0) }) else {
            throw Issue.selection
        }
        return lines
    }
}
