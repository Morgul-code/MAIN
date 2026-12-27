import Foundation
import MainDomain

enum MemoryRanker {
    struct Hit {
        let record: Record
        let data: Draft
        let score: Double
        let matched: Set<String>
    }

    // Every clause needs its own evidence. An alias lookup is atomic: the
    // name binding and the property must both fit, or neither is selected.
    // With at most four clauses we can examine every subset, rather than let
    // the first two aliases exhaust the four-record budget.
    struct EvidenceGroup {
        let required: [Hit]
        let optional: [Hit]
    }

    static func pack(_ groups: [EvidenceGroup], limit: Int = 4) -> [Hit] {
        precondition(groups.count <= 4 && limit >= 0)
        var best: [Hit] = []
        var chosen: [Int] = []
        var bestMask = 0
        for mask in 0..<(1 << groups.count) {
            let indices = groups.indices.filter {
                mask & (1 << (groups.count - 1 - $0)) != 0
            }
            var seen = Set<UUID>()
            let required = indices.flatMap { groups[$0].required }
                .filter { seen.insert($0.record.id).inserted }
            guard required.count <= limit else { continue }
            // Maximize answered clauses, then reserve space for other evidence.
            // If tied, keep the earliest clauses and the original rank order.
            if indices.count > chosen.count ||
                (indices.count == chosen.count &&
                    (required.count < best.count ||
                        (required.count == best.count && mask > bestMask))) {
                best = required
                chosen = indices
                bestMask = mask
            }
        }
        var seen = Set(best.map { $0.record.id })
        for hit in chosen.flatMap({ groups[$0].optional }) where best.count < limit {
            if seen.insert(hit.record.id).inserted { best.append(hit) }
        }
        return best
    }

    // Score each independent request. A rare word in one clause should not
    // displace the answer to another clause. Do not send query text to a model
    // to decide which clauses exist.
    private static let clauseLimit = 4

    // A real sentence boundary is stronger than a missing conjunction.
    // Recognize independent direct questions followed by an explicit polar
    // (yes/no) question with the same grammatical heads already supported
    // by retrieval. Do not reinterpret a quotation, hypothetical, command,
    // or a fragment of a sentence as an independent memory request.
    private static func standalonePolarBoundaries(_ question: String) -> String {
        guard !question.contains(where: { "\"«»„“”‘’':!,;".contains($0) }) else { return question }
        let pieces = question.components(separatedBy: "?")
        guard pieces.count >= 3, pieces.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true else { return question }
        let sentences = pieces.dropLast().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let polar = #"^(?:(?:ты|вы) (?:помнишь|помните)\b|(?:уже ли я|я уже)\s+[а-я-]+(?:ла|ли|л)\b|[а-я-]+(?:ла|ли|л)\s+ли\s+я\b)"#
        let interrogative = #"^(?:как\w*|где|когда|зачем|кто|что|кого|кому|кем|ч[её]м|чей|чья|ч[её]е|чьи|куда|откуда|почему|сколько|(?:у|в|во|к|на|из|о|от|по|с|для|за|под|до) (?:кого|кому|кем|что|ч[её]м|ка\w*|чего|сколько))\b"#
        let heads = sentences.map(\.normalized)
        guard heads.dropFirst().contains(where: { Intent.capture(polar, $0) != nil }),
              heads.allSatisfy({ head in
                  Intent.capture(#"\b(?:если|предположим|допустим|представь|гипотетически)\b"#, head) == nil &&
                  (Intent.capture(polar, head) != nil || Intent.capture(interrogative, head) != nil)
              }) else { return question }
        return sentences.joined(separator: "\n") + "?"
    }

    private static func allClauses(_ question: String) -> [String] {
        // A coordinated second question can start with an explicit subject
        // ("а ты ...?") or an inverted yes/no question ("а мог ли я ...?"),
        // not just an interrogative word. Do not split ordinary contrast
        // ("а не ...") or an unpunctuated subject/object list.
        // A relative or content clause belongs to its governing request;
        // a comma is not automatically a new independent retrieval slot.
        let embedded = standalonePolarBoundaries(question).replacingOccurrences(
            of: #"(о том|не помнишь|не помню),\s+(?=(?:как|что|где|когда)\b)"#,
            with: "$1 ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(
                of: #"((?:смотрел[аи]?|видел[аи]?|посмотрел[аи]?)\s+[^,;?!]+),\s+(?=где\s+[а-яе-]+(?:ли|ла|л)\b)"#,
                with: "$1 ", options: [.regularExpression, .caseInsensitive])
        let coordinated = embedded.replacingOccurrences(
            of: #"[,;?]\s*(?:а|и)\s+(?=(?:(?:ты|вы|я|мы)\s+(?!нет\b)|(?:мог|могла|могли|можешь|можете|можно|был|была|были|приходилось|доводилось)\s+ли\s+(?:ты|вы|я|мы|мне|тебе|нам|вам)\b))"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
        let inverted = coordinated.replacingOccurrences(
            of: #"\s+(?:и|а|или)\s+(?=[а-яе-]+(?:ла|ли|л)\s+ли\s+я\b)"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
        let parts = inverted.replacingOccurrences(
            of: #"(?:[,;?]\s*(?:а |и )?|\s+(?:и|а|или) )(?=(?:как\w*|где|когда|зачем|кто|что|кого|кому|кем|ч[её]м|чей|чья|ч[её]е|чьи|куда|откуда|почему|сколько|(?:у|в|во|к|на|из|о|от|по|с|для|за|под|до) (?:кого|кому|кем|что|ч[её]м|ка\w*|чего|сколько))\b)|\s+(?:и|или) (?=[a-z]{2,}\b|у |ее |домашн)"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\n").map(String.init)
        return parts
    }

    static func clauses(_ question: String) -> [String] {
        Array(allClauses(question).prefix(clauseLimit))
    }

    // A description can identify an object through an explicit function
    // statement. This limited two-record bridge does not treat arbitrary
    // semantic similarity or a model-suggested object name as identity.
    // The full authorized scope is inspected so ambiguous bindings or
    // properties cannot be resolved by ranking only a convenient subset.
    private static func describedStorage(_ clause: String, _ rows: [(Record, Draft)]) -> EvidenceGroup? {
        let pattern = #"^где (?:я )?(?:храню|хранится|хранятся|лежит|лежат|держу) (?:свой |мой )?(?:инструмент|устройство|приспособление|предмет|вещь) для ([^?!,;]+)\??$"#
        guard let description = Intent.capture(pattern, clause)?.first else { return nil }
        let purpose = SearchTerms.tokens(description)
        guard purpose.count >= 2 else { return nil }
        var bindings: [(Int, String, Set<String>)] = []
        let function = #"^для ([^.!?;]+?) (?:я )?(?:использую|применяю) ([^.!?;]+?)[.!]?$"#
        let uncertain = #"\b(?:не|никогда|если|возможно|наверное|хочу|планиру\w*|собираюсь|или)\b"#
        for (i, row) in rows.enumerated() where row.1.kind == .fact {
            let text = row.1.text.normalized
            guard Intent.capture(uncertain, text) == nil,
                  let match = Intent.capture(function, text), match.count == 2,
                  purpose.isSubset(of: SearchTerms.tokens(match[0])),
                  Intent.capture(#"\b(?:и|или|что-то|какой-то|инструмент|устройство|предмет|вещь)\b"#, match[1]) == nil else { continue }
            let entity = SearchTerms.tokens(match[1])
            guard !entity.isEmpty, entity.count <= 4 else { continue }
            bindings.append((i, match[1], entity))
        }
        guard bindings.count == 1, let binding = bindings.first else { return nil }
        let question = "Где находится " + binding.1
        let evidence = EvidenceSufficiency(question)
        let checks = SearchTerms.Requirements(question, typedRelation: evidence.relation)
        guard evidence.relation == .objectLocation, evidence.subject == binding.2 else { return nil }
        let properties = rows.indices.filter { j in
            let draft = rows[j].1
            guard j != binding.0, draft.kind == .fact else { return false }
            let text = draft.text.normalized
            let terms = SearchTerms(draft)
            // Match the actual grammatical storage object, not just a
            // topical token ("футляр для термометра" is not the thermometer).
            // Restrict indirect proof to compact, explicit owner assertions.
            let place = #"(?:в|во|на|у|под|около|возле|между|рядом с)\s+"#
            let reversed = Intent.capture(#"^([^.!?;]+?) я (?:храню|держу)\s+"# + place, text)?.first
            let forward = Intent.capture(#"^я (?:храню|держу)\s+([^.!?;]+?)\s+"# + place, text)?.first
            let possessed = Intent.capture(#"^((?:мой|моя|мое|мои) [^.!?;]+?) (?:лежит|хранится|находится)\s+"# + place, text)?.first
            guard let object = reversed ?? forward ?? possessed,
                  Intent.capture(#"^[^.!?;]+[.!]?$"#, text) != nil,
                  Intent.capture(uncertain, text) == nil else { return false }
            let name = object.replacingOccurrences(of: #"^(?:мой|моя|мое|мои|свой|своя|свое|свои) "#, with: "", options: .regularExpression)
            return SearchTerms.tokens(name) == binding.2 &&
                binding.2.isSubset(of: terms.words) && checks.permits(terms) && evidence.permits(terms)
        }
        guard properties.count == 1, let property = properties.first else { return nil }
        let link = rows[binding.0], value = rows[property]
        return EvidenceGroup(required: [
            Hit(record: link.0, data: link.1, score: 0, matched: purpose),
            Hit(record: value.0, data: value.1, score: 0, matched: binding.2)
        ], optional: [])
    }

    static func rank(_ question: String, _ rows: [(Record, Draft)], _ now: Date,
                     cached: [UUID: SearchTerms], similarities: [String: [UUID: Double]]) -> (hits: [Hit], ambiguous: Bool, exceedsBudget: Bool) {
        let generic = SearchTerms.tokens("предпочитать день место делать первый второй дом брать нравиться часто любимый получать")
        var frequency: [String: Int] = [:]
        let index = rows.map { row, draft in
            let entry = cached[row.id] ?? SearchTerms(draft)
            for term in entry.all { frequency[term, default: 0] += 1 }
            return entry
        }
        let termsByID = Dictionary(uniqueKeysWithValues: zip(rows.map { $0.0.id }, index))
        let segments = clauses(question)
        var groups: [EvidenceGroup] = [], ambiguous = false
        var priorSubject = Set<String>()
        for part in segments {
            let clause = part.normalized
            let proof = EvidenceSufficiency(clause, inherited: priorSubject)
            let query = SearchTerms.tokens(part).union(proof.refersBack ? proof.subject : [])
            let numbers = query.filter { $0.count >= 3 && $0.allSatisfy(\.isNumber) }
            let checks = SearchTerms.Requirements(clause, typedRelation: proof.relation)
            priorSubject = proof.referent
            let day = Intent.capture(#"\b(сегодня|завтра)\b"#, clause)?.first
            let target = day.map { Schedule.day(now, plus: $0 == "завтра" ? 1 : 0) }
            let dense = similarities[part] ?? [:]
            let anchors = query.filter { frequency[$0] != nil }
            let focus = anchors.subtracting(["встреча", "задача", "дедлайн", "собеседование", "вакансия"])
            let weights = Dictionary(uniqueKeysWithValues: anchors.map { term in
                (term, 1 + log(Double(rows.count + 1) / Double((frequency[term] ?? 0) + 1)))
            })
            let sum = weights.values.reduce(0, +)
            let bestVectors = dense.values.sorted(by: >).prefix(2)
            let bestVector = bestVectors.first ?? 0
            let gap = bestVector - (bestVectors.dropFirst().first ?? 0)
            let conjunction = clause.contains(" и ")
            // Discovery is allowed to be broad; evidence admission is not.
            // Lexical candidates already scan all permitted rows. This bounded
            // semantic fallback is considered only when the normal proof path
            // found no answer, and never authorizes an untyped similarity hit.
            let semanticWindow = Set(dense.filter { termsByID[$0.key] != nil }.sorted {
                $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value > $1.value
            }.prefix(20).map(\.key))
            var candidates: [Hit] = []
            var directFallback: [Hit] = []
            for (i, pair) in rows.enumerated() {
                let (record, draft) = pair, entry = index[i]
                guard checks.permits(entry), numbers.isEmpty || numbers.isSubset(of: entry.all),
                      proof.relation != .documentedActivity || draft.kind == .fact else { continue }
                if let target, draft.isTask {
                    guard let when = draft.booking?.start ?? draft.due, Schedule.day(when) == target else { continue }
                }
                let match = anchors.intersection(entry.all)
                let vector = dense[record.id] ?? 0
                let dated = target != nil && draft.isTask
                let genericOnly = !dated && !query.isSubset(of: generic) && match.isSubset(of: generic) && vector < 0.425
                let semantic = vector >= bestVector - 0.01 && (vector >= 0.50 || vector >= 0.425 && gap > 0.08)
                let weakVector = !dense.isEmpty && dense[record.id] != nil && vector < 0.32 &&
                    !dated && match.count < 2 && !query.isSubset(of: match) && !draft.isTask &&
                    draft.sensitivity != .device && draft.kind != .hypothesis &&
                    entry.topic.isDisjoint(with: match) && entry.metadata.isDisjoint(with: match)
                let ordinary = !genericOnly && (!match.isEmpty || dated || semantic) && !weakVector
                if !ordinary {
                    // A referential typed clause already has an explicit
                    // subject carried from the previous request. Its unique
                    // exact direct proof may be missed by the dense window
                    // because the current clause contains only a pronoun.
                    let carried = proof.refersBack && !proof.subject.isEmpty && proof.hasDirectSubject(entry)
                    // A closed activity claim can have no shared surface
                    // noun with its source. Its literal owner/action/domain
                    // proof itself is discovery, not untyped similarity.
                    let closedActivity = proof.relation == .documentedActivity && proof.permits(entry)
                    guard semanticWindow.contains(record.id) || carried || closedActivity, draft.kind == .fact,
                          proof.relation != nil, !proof.subject.isEmpty || closedActivity,
                          proof.hasDirectSubject(entry), proof.permits(entry) else { continue }
                }
                let lexical = match.reduce(0.0) { partial, term in
                    partial + weights[term, default: 0] * (entry.topic.contains(term) ? 1.15 :
                        entry.words.contains(term) ? 1 : 0.82)
                } / max(sum, 1)
                var score = lexical + (dated ? 0.5 : 0)
                if dense[record.id] != nil { score = 0.25 * score + max(0, vector - 0.25) * 2 }
                if clause.contains("после ") && entry.raw.contains("после ") { score += 0.13 }
                if clause.contains("детств") && entry.raw.contains("вырос") { score += 0.09 }
                // A compact statement about the subject beats incidental mentions in long records.
                if !match.isEmpty { score += 0.09 * Double(match.count) / Double(max(1, entry.words.count)) }
                if draft.confidence == .verified { score += 0.015 }
                if draft.kind == .hypothesis { score -= 0.015 }
                if dated && draft.priority == .high { score += 0.01 }
                let hit = Hit(record: record, data: draft, score: score, matched: match)
                if ordinary { candidates.append(hit) }
                else { directFallback.append(hit) }
            }
            candidates.sort {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.record.updated != $1.record.updated { return $0.record.updated > $1.record.updated }
                return $0.record.id.uuidString < $1.record.id.uuidString
            }
            guard !candidates.isEmpty || !directFallback.isEmpty else {
                if let group = describedStorage(clause, rows) { groups.append(group) }
                continue
            }
            var linkedAnswer = false
            // Follow at most one explicit name binding inside this permission scope.
            // A lookup by nickname may need both the name and a property of the object.
            for link in candidates.prefix(3) where link.data.kind == .fact {
                let pattern = #"^(.+?)\s+(?:называется|зовется|(?:я )?прозвал[аи]?|(?:я )?назвал[аи]?|по кличке) [«"]?([\p{L}-]+)"#
                guard let names = Intent.capture(pattern, link.data.text.normalized) else { continue }
                let object = SearchTerms.tokens(names[0]).subtracting(["предпочитать", "звать"])
                let alias = SearchTerms.tokens(names[1])
                let known = object.union(alias).union(["звать", "предпочитать"])
                let attribute = query.subtracting(known)
                guard !attribute.isEmpty else { continue }
                let bridge = query.isDisjoint(with: alias) ? alias : object
                guard link.matched.contains(where: object.union(alias).contains) else { continue }
                let linked = index.indices.filter { j in
                    rows[j].0.id != link.record.id && !index[j].words.isDisjoint(with: bridge) &&
                    !index[j].words.isDisjoint(with: attribute) && checks.permits(index[j]) &&
                    proof.permits(index[j], aliasSubject: bridge) &&
                    rows[j].1.kind == .fact && numbers.isSubset(of: index[j].all)
                }
                if linked.count == 1, let j = linked.first {
                    linkedAnswer = true
                    let property = Hit(record: rows[j].0, data: rows[j].1, score: link.score, matched: [])
                    groups.append(EvidenceGroup(required: [link, property], optional: []))
                    break
                }
            }
            if linkedAnswer { continue }
            let sufficient = candidates.filter { hit in
                guard let terms = termsByID[hit.record.id] else { return false }
                return proof.permits(terms)
            }
            guard let first = sufficient.first else {
                if directFallback.isEmpty, let group = describedStorage(clause, rows) {
                    groups.append(group)
                    continue
                }
                // One directly proven record may rescue a failed discovery.
                // Multiple fallback facts are not silently treated as a
                // single verified answer; preserve the ordinary no-result path.
                if directFallback.count == 1, let rescued = directFallback.first {
                    // A second direct proof anywhere in the permitted scope,
                    // including beyond the discovery window, blocks rescue.
                    let otherProof = rows.enumerated().contains { i, pair in
                        pair.0.id != rescued.record.id && pair.1.kind == .fact &&
                        checks.permits(index[i]) && numbers.isSubset(of: index[i].all) &&
                        proof.hasDirectSubject(index[i]) && proof.permits(index[i])
                    }
                    if !otherProof {
                        groups.append(EvidenceGroup(required: [rescued], optional: []))
                    }
                }
                continue
            }
            let sufficientIDs = Set(sufficient.map { $0.record.id })
            var extra: [Hit] = []
            for other in candidates where other.record.id != first.record.id {
                let subject = other.data.sensitivity == .device && !focus.isEmpty && focus.isSubset(of: other.matched)
                guard subject || sufficientIDs.contains(other.record.id) else { continue }
                let related = other.data.kind == .hypothesis && other.matched.isSuperset(of: first.matched)
                let close = first.score - other.score <= 0.035 && (first.matched == other.matched || dense.isEmpty)
                let complementary = conjunction && !other.matched.subtracting(first.matched).isEmpty &&
                    !first.matched.subtracting(other.matched).isEmpty && other.score > first.score * 0.36 &&
                    (dense.isEmpty || dense[other.record.id, default: 0] > bestVector - 0.16)
                if subject || related || close || complementary {
                    if close, day == nil, !first.data.isTask, !other.data.isTask,
                       first.data.kind == .fact, other.data.kind == .fact,
                       Intent.capture(#"^(?:когда|во сколько|где|куда|кто|какой|какая|какое)\b"#, clause) != nil,
                       first.matched == other.matched {
                        ambiguous = true
                    }
                    extra.append(other)
                }
            }
            groups.append(EvidenceGroup(required: [first], optional: extra))
        }
        let required = Set(groups.flatMap { $0.required.map(\.record.id) })
        // A partial pack must not be presented as a complete answer. The
        // four-record budget includes both parts of every alias proof.
        let exceedsBudget = !groups.isEmpty &&
            (allClauses(question).count > clauseLimit || required.count > clauseLimit)
        return (pack(groups), ambiguous, exceedsBudget)
    }
}
