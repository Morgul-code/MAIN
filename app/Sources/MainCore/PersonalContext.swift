import Foundation
import MainDomain

package struct PersonalContext: Equatable, Sendable {
    package let ids: [UUID]
    package let payload: String
    package let clarification: String?
    // Coverage describes the retrieval mechanism, not confidence in an answer.
    // It is local UI metadata, never a provider field or archived conversation.
    package enum SearchCoverage: Equatable, Sendable {
        case hybrid, partial, lexical

        package var label: String {
            switch self {
            case .hybrid: "Память: смысловой и текстовый поиск"
            case .partial: "Память: неполный смысловой поиск"
            case .lexical: "Память: только поиск по словам"
            }
        }

        package var detail: String {
            switch self {
            case .hybrid: "Смысловой и текстовый поиск применены ко всем доступным записям. Это не гарантия полноты ответа."
            case .partial: "Для части доступных записей использовался только поиск по словам. Важные сведения могли не попасть в ответ."
            case .lexical: "Смысловой поиск не применялся. Иначе сформулированные сведения могли не попасть в ответ."
            }
        }
    }

    package private(set) var searchCoverage: SearchCoverage? = nil

    func markingSearchCoverage(_ coverage: SearchCoverage) -> Self {
        // No unrelated-chat labels or metadata revealing merely that memory
        // exists. An empty lookup retains the exact empty-context semantics.
        guard !ids.isEmpty || !sources.isEmpty else { return self }
        var copy = self
        copy.searchCoverage = coverage
        return copy
    }
    // These labels are displayed only on the originating device. Neither the provider
    // payload nor the manually saved conversation contains them.
    package struct Source: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let reference, label, provenance: String
        package let tentative: Bool
        // Bounded text for a local clarification, never supplied to a model.
        package let preview: String?
        fileprivate let owner: UUID
        fileprivate let revision: Int
        fileprivate let mode: Mode
        fileprivate let registration: String?
        fileprivate var scope: UUID?
        fileprivate var generation: Int?
        fileprivate var session: UUID?
        fileprivate(set) var localDisplayOnly = false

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
    // Explicit, deterministic lookup of a saved card. Never sends the card
    // or query to a model and never grants new context permissions.
    package struct ExactReply: Sendable {
        package let answer: String
        package let sources: [Source]
        func binding(scope: UUID, generation: Int, session: UUID?, localDisplay: Bool = false) -> Self {
            var bound = sources
            for index in bound.indices {
                bound[index].scope = scope
                bound[index].generation = generation
                bound[index].session = session
                bound[index].localDisplayOnly = localDisplay
            }
            return Self(answer: answer, sources: bound)
        }
    }

    // Narrow explicit read-only memory requests. Do not match quotation,
    // hypotheticals, mixed advice/actions, or arbitrary first-person questions.
    package static func explicitRecall(_ input: String) -> Bool { recallTopic(input) != nil }

    static func recallTopic(_ input: String) -> String? {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.contains(where: \.isNewline), q.count <= 200,
              let subject = Intent.capture(#"^(?:что ты помнишь|что записано в памяти) (?:о|об|обо) ([\p{L}\p{N}-]+(?: [\p{L}\p{N}-]+){0,11})\??$"#, q)?.first else { return nil }
        let mixed = Set("и а или но если чтобы что кто где как когда почему зачем сколько посоветуй предложи расскажи скажи ответь придумай помоги сравни напиши проверь запомни забудь сделай".split(separator: " "))
        return mixed.isDisjoint(with: subject.normalized.split(separator: " ")) ? subject : nil
    }


    /// A separate local memory-display route for direct owner requests to
    /// inspect saved memory. It does not imply inference access or consent to
    /// send stored records to the currently selected model.
    package static func memoryAccessQuery(_ input: String) -> LocalQuery? {
        guard input.count <= 200, !input.contains(where: { $0.isNewline || "\"«»“”`".contains($0) }) else { return nil }
        var q = input.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!? "))
        q = q.replacingOccurrences(of: #"[, ]+"#, with: " ", options: .regularExpression)
        q = q.replacingOccurrences(of: #"^(?:(?:так|ну|мэйн|майн|давай|пожалуйста|попробуй|можешь|можно|а ну|а) +)+"#,
                                   with: "", options: .regularExpression)
        q = q.replacingOccurrences(of: #" +(?:пожалуйста|что там видно|что там есть|что там записано)$"#,
                                   with: "", options: .regularExpression)
        let destination = #"(?:к (?:моей |своей |локальной )?памяти|в (?:мою |свою |локальную )?память)"#
        let consult = #"(?:обратись|обратиться|загляни|заглянуть|посмотри|посмотреть)"#
        let inspect = #"(?:покажи|показать|посмотри|посмотреть|проверь|проверить|открой|открыть|выведи)"#
        let patterns = ["^" + consult + " " + destination + "$",
                        "^" + destination + " " + consult + "$",
                        "^(?:" + inspect + " )?(?:мою |моя |свою |локальную )?память$",
                        "^(?:мою |свою |локальную )?память " + inspect + "$",
                        #"^(?:/память|что ты помнишь|что ты помнишь обо мне|что ты знаешь обо мне|что у тебя в памяти|что записано в (?:моей )?памяти|что есть в (?:моей )?памяти)$"#]
        if patterns.contains(where: { Intent.capture($0, q) != nil }) { return .recent }
        if let topic = Intent.capture("^" + consult + " " + destination + #" (?:о|об|обо) (.+)$"#, q)?.first {
            let question = "Что ты помнишь о " + topic + "?"
            if recallTopic(question) != nil { return .recall(question) }
        }
        return nil
    }

    package static let unconfirmedRecall =
        "Не могу подтвердить ответ по доступной памяти. Это не означает, что записи нет. Уточните предмет, используйте /поиск слова или откройте нужную карточку через /сверить."

    package static func exactQuery(_ input: String) -> String? {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = Intent.capture(#"^(?:/сверить|сверь запись)(?:[ :]+([^\r\n]+))?$"#, q) {
            return match[0].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A malformed explicit command is still local; never forward it.
        if Intent.capture(#"^(?:/сверить|сверь запись)\b"#, q) != nil { return "" }
        return nil
    }

    // Explicit local candidate browsing is NOT question answering. It never
    // supplies these possible matches to a provider or writes new memory.
    package static func candidateQuery(_ input: String) -> String? {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = Intent.capture(#"^/поиск(?:[ :]+([^\r\n]+))?$"#, q) {
            return m[0].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if Intent.capture(#"^/поиск\b"#, q) != nil { return "" }
        return nil
    }

    static func candidateReply(_ raw: String, records: [Record], mode: Mode, now: Date) -> ExactReply {
        let help = ExactReply(answer: "Напишите /поиск и несколько слов о записи. Например: /поиск учебный проект. Это поиск карточек, а не ответ на вопрос.", sources: [])
        guard mode == .local else {
            return .init(answer: "Поиск карточек доступен только в локальном режиме. Запрос модели не отправлен.", sources: [])
        }
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count <= 160, Intent.capture(#"^[\p{L}\p{N}-]+(?: [\p{L}\p{N}-]+){0,7}$"#, q) != nil else { return help }
        let wanted = SearchTerms.tokens(q)
        guard !wanted.isEmpty else { return help }
        // Match every requested term in the actual text, not record labels,
        // metadata, or untyped vector resemblance. This is intentionally a
        // narrow browse affordance, not an exhaustive semantic search.
        let rows = authorizedRows(records, mode: .local, audience: nil, now: now)
        let matches = rows.compactMap { row, draft -> (Record, Draft, Bool, Int)? in
            let terms = SearchTerms(draft)
            guard wanted.isSubset(of: terms.words) else { return nil }
            return (row, draft, draft.text.normalized.contains(q.normalized), terms.words.count)
        }.sorted { a, b in
            if a.2 != b.2 { return a.2 }
            if a.3 != b.3 { return a.3 < b.3 }
            return a.0.id.uuidString < b.0.id.uuidString
        }
        guard !matches.isEmpty else {
            return .init(answer: "Совпадений в доступных карточках по всем значимым словам не найдено. Это не доказывает, что сведения отсутствуют. Попробуйте другие слова или /сверить #номер.", sources: [])
        }
        let result = localClarification("Найдены возможные совпадения в карточках. Это не подтверждённый ответ на вопрос. Откройте источник для сверки; запрос к модели не отправлен.",
            candidates: matches.map { ($0.0, $0.1) }, mode: .local, audience: nil)
        return .init(answer: result.clarification ?? "Откройте карточки для сверки.", sources: result.sources)
    }

    package enum LocalQuery: Equatable, Sendable { case exact(String), browse(String), recall(String), recent }

    /// The explicit local display channel is not inference context and never
    /// leaves the Mac. It reuses evidence policy and exact saved-card text
    /// instead of asking the selected provider to infer a personal fact.
    static func localDisplay(_ query: LocalQuery, records: [Record], usable: [Record], now: Date) -> ExactReply {
        switch query {
        case .recent:
            let rows = authorizedRows(usable, mode: .local, audience: nil, now: now)
                .filter { !$0.1.isTask && $0.1.rules == nil && $0.1.observed <= now }
                .sorted { a, b in
                    if a.1.observed != b.1.observed { return a.1.observed > b.1.observed }
                    return a.0.id.uuidString < b.0.id.uuidString
                }
            guard !rows.isEmpty else {
                return .init(answer: "Сейчас нет доступных актуальных карточек памяти. Это не означает, что весь архив пуст. Можно уточнить тему или открыть раздел «Память».", sources: [])
            }
            let visible = Array(rows.prefix(6))
            let excerpts = visible.map { row, draft in
                let text = String(draft.text.prefix(300)) + (draft.text.count > 300 ? "…" : "")
                return "• " + text + " · " + Intent.reference(row) + " · " + draft.confidence.rawValue
            }.joined(separator: "\n")
            let sources = visible.map { row, draft in makeSource(row, draft, mode: .local, audience: nil) }
            return .init(answer: "Доступных актуальных карточек памяти: \(rows.count). Недавние записи:\n" + excerpts +
                "\nЭто сохранённые сведения, а не знание модели. Уточните, что именно нужно вспомнить.", sources: sources)
        case .exact(let name):
            return exactReply(name, records: records, usable: usable, mode: .local, audience: nil, now: now)
        case .browse(let words):
            return candidateReply(words, records: usable, mode: .local, now: now)
        case .recall(let input):
            guard let topic = recallTopic(input) else { return .init(answer: unconfirmedRecall, sources: []) }
            let selected = retrieve(input, records: usable, mode: .local, now: now)
            if let message = selected.clarification {
                return .init(answer: message, sources: selected.sources)
            }
            if !selected.ids.isEmpty {
                let allowed = authorizedRows(usable, mode: .local, audience: nil, now: now)
                let rows = selected.ids.compactMap { id in allowed.first(where: { $0.0.id == id }) }
                guard rows.count == selected.ids.count else { return .init(answer: unconfirmedRecall, sources: []) }
                // Quote the facts themselves, maintaining source and
                // confidence rather than fabricating a synthesized answer.
                let text = rows.map { row, draft in
                    "• " + draft.text + " · " + Intent.reference(row) + " · " + draft.confidence.rawValue
                }.joined(separator: "\n")
                return .init(answer: "Найдены сохранённые карточки для сверки:\n" + text + "\nЭто выдержки из локальной памяти, не проверка внешних источников.", sources: selected.sources)
            }
            // Topic queries sometimes have insufficient evidence for a
            // precise answer. Browse potential cards instead of pretending
            // the unknown fact is absent or switching provider.
            let browse = candidateReply(topic, records: usable, mode: .local, now: now)
            // Preserve the established no-evidence contract, including an
            // offline restart. A topic match is only a possible card.
            return browse.sources.isEmpty ? .init(answer: unconfirmedRecall, sources: []) : browse
        }
    }

    static func exactReply(_ name: String, records: [Record], usable: [Record], mode: Mode,
                           audience: String?, now: Date) -> ExactReply {
        let missing = ExactReply(answer: "Нет одной доступной актуальной записи с таким названием или номером. Сверьте номер # из раздела «Память» или «Задачи».", sources: [])
        guard !name.isEmpty else {
            return .init(answer: "Напишите /сверить #номер или /сверить точное название записи.", sources: [])
        }
        let query = name.normalized
        guard Set(records.map(\.owner)).count == 1, Set(records.map(\.id)).count == records.count else { return missing }
        let matches = records.filter { row in
            guard let d = row.current else { return false }
            if query.hasPrefix("#") { return Intent.reference(row) == query }
            return d.text.normalized == query
        }
        guard matches.count == 1, let row = matches.first,
              let (_, d) = authorizedRows(usable, mode: mode, audience: audience, now: now)
                .first(where: { $0.0 == row }) else { return missing }
        var lines = ["Сохранённая запись · не проверка внешнего источника.",
                     "\(Intent.reference(row)) · версия \(row.revision) · \(d.kind.rawValue) · \(d.confidence.rawValue)",
                     d.text, "Источник · \(d.source) · \(Intent.dateText(d.observed))"]
        if let due = d.due { lines.append("Срок · " + Intent.dateText(due)) }
        if let b = d.booking {
            lines.append("\(b.type.rawValue) · \(b.minutes) мин · \(b.travelDescription)")
            if let start = b.start, let end = b.end {
                lines.append("Начало · " + Intent.dateText(start) + " · конец " + Intent.dateText(end))
            } else { lines.append("Время начала не задано.") }
        }
        if let c = d.course {
            lines.append("Формула из записи:\n" + c.formula)
            lines.append("Расчёт по сохранённой формуле · " + c.result.message)
            if let deadline = c.deadline { lines.append("Срок предмета · " + Intent.dateText(deadline)) }
        }
        if let job = d.vacancy {
            lines.append("Статус по записи · " + job.stage.rawValue + " · " + job.format.rawValue)
            if !job.stack.isEmpty { lines.append("Стек · " + job.stack) }
            if let deadline = job.deadline { lines.append("Срок вакансии · " + Intent.dateText(deadline)) }
            lines.append(job.checked.map { "Дата проверки со слов владельца · " + Intent.dateText($0) } ?? "Проверка источника не отмечена.")
        }
        if let w = d.training {
            lines.append("Длительность · " + (w.minutes.map { "\($0) мин" } ?? "не указана"))
            lines.append("Нагрузка \(w.load.map(String.init) ?? "?")/10 · восстановление \(w.recovery.map(String.init) ?? "?")/10")
            for (label, value) in [("Приёмы", w.techniques), ("Трудности", w.difficulty), ("Следующий раз", w.next)] where !value.isEmpty {
                lines.append(label + " · " + value)
            }
        }
        return .init(answer: lines.joined(separator: "\n"), sources: [makeSource(row, d, mode: mode, audience: audience)])
    }

    private static func makeSource(_ row: Record, _ d: Draft, mode: Mode, audience: String?,
                                   preview: String? = nil) -> Source {
        Source(id: row.id, reference: Intent.reference(row) + " · версия \(row.revision)",
               label: d.kind.rawValue + " · " + d.confidence.rawValue,
               provenance: d.source + " · " + Intent.dateText(d.observed),
               tentative: d.kind == .hypothesis, preview: preview, owner: row.owner, revision: row.revision,
               mode: mode, registration: mode == .cloud ? audience : nil)
    }

    private static func localClarification(_ message: String, candidates: [(Record, Draft)],
                                           mode: Mode, audience: String?) -> Self {
        var seen = Set<UUID>()
        let unique = candidates.filter { seen.insert($0.0.id).inserted }
        let suffix = unique.count > 4 ? " Показаны первые четыре; остальные доступны в разделе «Память»." : ""
        var result = Self(ids: [], payload: "", clarification: message + suffix,
                          destination: mode, registration: audience)
        result.sources = unique.prefix(4).map { row, draft in
            let preview = String(draft.text.prefix(120)) + (draft.text.count > 120 ? "…" : "")
            return makeSource(row, draft, mode: mode, audience: audience, preview: preview)
        }
        return result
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
        guard mode != .demo, !question.normalized.isEmpty, !Dialogue.statusQuery(question), exactQuery(question) == nil, candidateQuery(question) == nil,
              mode != .cloud || !Conversation.blocksRemote(question),
              !records.isEmpty else { return [] }
        if Intent.capture(#"\b(?:тебе (?:самому )?(?:нрав[ия]тся|удобнее)|ты (?:любишь|предпочитаешь))\b"#, question) != nil {
            return []
        }
        // Ordinary general-purpose material advice does not ask what the
        // owner stored or previously did, even if a related memory exists.
        if Intent.capture(#"^какой материал можно использовать\b"#, question.normalized) != nil,
           Intent.capture(#"\b(?:я|мне|меня|мой|моя|мое|мои|моего|моей|наше|наш)\b"#, question.normalized) == nil {
            return []
        }
        return authorizedRows(records, mode: mode, audience: audience, now: now)
    }

    static func authorizedRows(_ records: [Record], mode: Mode, audience: String?, now: Date) -> [(Record, Draft)] {
        guard mode != .demo, !mode.isolatedCloud, Set(records.map(\.owner)).count == 1,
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
                let conflicting: [(Record, Draft)]
                if explicit {
                    conflicting = groups[key] ?? []
                } else if let point = slot(d) {
                    conflicting = allowed.filter { slot($0.1)?.0 == point.0 }
                } else { conflicting = [] }
                return localClarification(
                    "В памяти разные сведения\(topic). Какая запись актуальна? Откройте запись для сверки; отметьте остальные устаревшими, если это нужно.",
                    candidates: conflicting, mode: mode, audience: audience)
            }
        }
        if selection.ambiguous {
            return localClarification("Подходит несколько записей. Откройте запись для сверки или уточните, о какой именно идёт речь.",
                                      candidates: best.map { ($0.record, $0.data) }, mode: mode, audience: audience)
        }
        // Ranking examines the entire approved record. A prefix is not a
        // faithful evidence excerpt: the answer, negation, or qualifier may
        // occur later. Keep compound/alias evidence atomic and never send a
        // partial assertion. Until exact supporting spans can be proven, show
        // the complete authorized cards locally instead of calling a model.
        if best.contains(where: { hit in
            let d = hit.data
            return d.text.count > 360 ||
                (d.course?.result.message.count ?? 0) > 180 ||
                (d.vacancy?.stack.count ?? 0) > 160 ||
                (d.kind == .hypothesis && d.verification.count > 100)
        }) {
            return localClarification(
                "Найдены записи, которые не помещаются целиком в справку для модели. Чтобы не потерять важные сведения, ответ модели не запрошен. Откройте карточки для сверки.",
                candidates: best.map { ($0.record, $0.data) }, mode: mode, audience: audience)
        }
        let items = best.map { candidate in
            let d = candidate.data
            var value = ["kind": d.kind.rawValue, "status": d.confidence.rawValue,
                         "text": d.text, "category": d.category.rawValue]
            if let date = d.due ?? d.course?.deadline ?? d.vacancy?.deadline { value["dueUTC"] = date.ISO8601Format() }
            if let b = d.booking {
                if let date = b.start { value["startUTC"] = date.ISO8601Format() }
                value["durationMinutes"] = String(b.minutes)
                if b.travel == b.travelBack { value["travelEachWayMinutes"] = String(b.travel) }
                else {
                    value["travelOutMinutes"] = String(b.travel)
                    value["travelBackMinutes"] = String(b.travelBack)
                }
                value["constraint"] = b.type.rawValue
            }
            if let course = d.course { value["calculation"] = course.result.message }
            if let job = d.vacancy {
                value["stage"] = job.stage.rawValue
                value["skills"] = job.stack
            }
            if d.kind == .hypothesis { value["test"] = d.verification }
            return value
        }
        guard let data = try? Codec.encode(items) else { return .empty }
        var result = Self(ids: best.map(\.record.id), payload: String(decoding: data, as: UTF8.self), clarification: nil,
                          destination: mode, registration: audience)
        result.sources = best.map { makeSource($0.record, $0.data, mode: mode, audience: audience) }
        return result
    }
}
