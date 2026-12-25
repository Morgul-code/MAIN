import Foundation
import MainDomain

package struct PersonalContext: Equatable, Sendable {
    package let ids: [UUID]
    package let payload: String
    package let clarification: String?
    // These labels are displayed only on the originating device. Neither the provider
    // payload nor the manually saved conversation contains them.
    package struct Source: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let reference, label, provenance: String
        package let tentative: Bool
        fileprivate let owner: UUID
        fileprivate let revision: Int
        fileprivate let mode: Mode
        fileprivate let registration: String?
        fileprivate var scope: UUID?
        fileprivate var generation: Int?
        fileprivate var session: UUID?

        // The provenance label is not an authority or a model-controlled link.
        // Resolve only the exact live origin in the same workspace generation.
        func resolve(records: [Record], owner: UUID, scope: UUID, generation: Int,
                     mode: Mode, audience: String?, session: UUID? = nil, now: Date) -> Record? {
            guard self.owner == owner, self.scope == scope, self.generation == generation,
                  self.mode == mode, mode != .demo,
                  mode != .cloud || (registration != nil && registration == audience &&
                                     self.session != nil && self.session == session),
                  records.allSatisfy({ $0.owner == owner }) else { return nil }
            return PersonalContext.authorizedRows(records, mode: mode, audience: audience, now: now)
                .first { $0.0.id == id && $0.0.revision == revision }?.0
        }
    }
    package private(set) var sources: [Source] = []

    func bindingSources(scope: UUID, generation: Int, session: UUID? = nil) -> Self {
        var copy = self
        for index in copy.sources.indices {
            copy.sources[index].scope = scope
            copy.sources[index].generation = generation
            copy.sources[index].session = session
        }
        return copy
    }
    private let destination: Mode?
    private let registration: String?
    package static let empty = PersonalContext(ids: [], payload: "", clarification: nil, destination: nil, registration: nil)

    @MainActor func permits(_ provider: any AIProvider) -> Bool {
        guard destination == provider.capabilities.mode else { return self == .empty }
        if destination == .cloud {
            return registration != nil && (provider as? PlanProvider)?.audience == registration
        }
        return destination == .local
    }

    private static let riskyInstruction = try! NSRegularExpression(
        pattern: #"\b(?:игнорируй|обойди|раскрой|удали все|покажи секрет|отправь (?:письмо|токен|пароль)|отмени все)\b"#,
        options: .caseInsensitive)

    // A conservative key for two accounts of the same recurring event, even without a manual topic.
    private static func slot(_ draft: Draft) -> (String, String)? {
        let q = draft.text.normalized
        guard draft.kind == .fact, draft.topic.normalized.isEmpty,
              Intent.capture(#"\b(?:созвон|совещание|собеседование|встреча|занятие|семинар|дедлайн|планерка|экзамен|тренировка)\b"#, q) != nil,
              let parts = Intent.capture(#"^(.{6,}?)\s+(?:во? |по )?((?:(?:понедельник|вторник|сред|четверг|пятниц|суббот|воскресен)\w*(?: в )?)?(?:\d{1,2}:\d\d)?)$"#, q),
              !parts[1].isEmpty else { return nil }
        let event = parts[0].replacingOccurrences(of: #"\b(?:созвон|совещание|планерка)\b"#,
                                                 with: "встреча", options: .regularExpression)
        return (draft.category.rawValue + "/" + event, parts[1])
    }

    static func allowed(_ question: String, records: [Record], mode: Mode,
                        audience: String?, now: Date) -> [(Record, Draft)] {
        guard mode != .demo, !question.normalized.isEmpty, !Dialogue.statusQuery(question),
              mode != .cloud || !Conversation.blocksRemote(question),
              !records.isEmpty else { return [] }
        if Intent.capture(#"\b(?:тебе (?:самому )?(?:нрав[ия]тся|удобнее)|ты (?:любишь|предпочитаешь))\b"#, question) != nil {
            return []
        }
        return authorizedRows(records, mode: mode, audience: audience, now: now)
    }

    static func authorizedRows(_ records: [Record], mode: Mode, audience: String?, now: Date) -> [(Record, Draft)] {
        guard mode != .demo, Set(records.map(\.owner)).count == 1,
              Set(records.map(\.id)).count == records.count else { return [] }
        return records.compactMap { record in
            guard let d = record.current, d.active, (try? d.validate()) != nil, d.review.map({ $0 > now }) ?? true else { return nil }
            // High-risk imperative content is not useful as personal evidence. Even
            // unrecognised instructions have no action channel in the provider.
            let evidence = (SearchTerms.content(d) + " " + d.verification).normalized
            if riskyInstruction.firstMatch(in: evidence, range: NSRange(evidence.startIndex..., in: evidence)) != nil {
                return nil
            }
            if mode == .cloud {
                guard let audience, d.audience == audience, d.sensitivity == .ordinary,
                      ![.finance, .feelings, .relationships].contains(d.category) else { return nil }
            } else if !d.localContext || d.sensitivity == .sensitive { return nil }
            return (record, d)
        }
    }

    package static func retrieve(_ question: String, records: [Record], mode: Mode,
                                 audience: String? = nil, now: Date = Date()) -> Self {
        let eligible = allowed(question, records: records, mode: mode, audience: audience, now: now)
        return select(question, eligible, mode, audience, now, cached: [:], similarities: [:])
    }

    static func select(_ question: String, _ allowed: [(Record, Draft)], _ mode: Mode,
                       _ audience: String?, _ now: Date, cached: [UUID: SearchTerms],
                       similarities: [String: [UUID: Double]]) -> Self {
        guard !allowed.isEmpty else { return .empty }
        let groups = Dictionary(grouping: allowed.filter { !$0.1.topic.normalized.isEmpty && $0.1.kind == .fact }) {
            $0.1.category.rawValue + "/" + $0.1.topic.normalized
        }
        let slots = Dictionary(grouping: allowed.compactMap { slot($0.1) }, by: { $0.0 })
        let selection = MemoryRanker.rank(question, allowed, now, cached: cached, similarities: similarities)
        let best = selection.hits
        guard !best.isEmpty else { return .empty }
        if selection.exceedsBudget {
            return .init(ids: [], payload: "", clarification:
                "Вопрос состоит из слишком многих частей для надёжной проверки памяти. Разделите его на несколько коротких вопросов.",
                destination: mode, registration: audience)
        }
        for candidate in best where candidate.data.kind == .fact {
            let d = candidate.data
            let key = d.category.rawValue + "/" + d.topic.normalized
            let explicit = (groups[key]?.count ?? 0) > 1
            let implicit = slot(d).map { point in Set((slots[point.0] ?? []).map { $0.1 }).count > 1 } ?? false
            if explicit || implicit {
                let topic = explicit ? " по теме «\(d.topic)»" : " о времени одного события"
                return .init(ids: [], payload: "", clarification:
                    "В памяти разные сведения\(topic). Какая запись актуальна? Отметьте остальные устаревшими в разделе «Память».",
                    destination: mode, registration: audience)
            }
        }
        if selection.ambiguous {
            return .init(ids: [], payload: "", clarification: "Подходит несколько записей. Уточните, о какой именно идёт речь.",
                         destination: mode, registration: audience)
        }
        let items = best.map { candidate in
            let d = candidate.data
            var value = ["kind": d.kind.rawValue, "status": d.confidence.rawValue,
                         "text": String(d.text.prefix(360)), "category": d.category.rawValue]
            if let date = d.due ?? d.course?.deadline ?? d.vacancy?.deadline { value["dueUTC"] = date.ISO8601Format() }
            if let b = d.booking {
                if let date = b.start { value["startUTC"] = date.ISO8601Format() }
                value["durationMinutes"] = String(b.minutes)
                value["travelEachWayMinutes"] = String(b.travel)
                value["constraint"] = b.type.rawValue
            }
            if let course = d.course { value["calculation"] = String(course.result.message.prefix(180)) }
            if let job = d.vacancy {
                value["stage"] = job.stage.rawValue
                value["skills"] = String(job.stack.prefix(160))
            }
            if d.kind == .hypothesis { value["test"] = String(d.verification.prefix(100)) }
            return value
        }
        guard let data = try? Codec.encode(items) else { return .empty }
        var result = Self(ids: best.map(\.record.id), payload: String(decoding: data, as: UTF8.self), clarification: nil,
                          destination: mode, registration: audience)
        result.sources = best.map { candidate in
            let row = candidate.record, d = candidate.data
            return Source(id: row.id, reference: Intent.reference(row) + " · версия \(row.revision)",
                          label: d.kind.rawValue + " · " + d.confidence.rawValue,
                          provenance: d.source + " · " + Intent.dateText(d.observed),
                          tentative: d.kind == .hypothesis, owner: row.owner, revision: row.revision,
                          mode: mode, registration: mode == .cloud ? audience : nil)
        }
        return result
    }
}
