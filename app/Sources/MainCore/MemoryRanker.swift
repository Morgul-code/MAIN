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

    private static func allClauses(_ question: String) -> [String] {
        // A coordinated second question can start with an explicit subject
        // ("а ты ...?") or an inverted yes/no question ("а мог ли я ...?"),
        // not just an interrogative word. Do not split ordinary contrast
        // ("а не ...") or an unpunctuated subject/object list.
        let coordinated = question.replacingOccurrences(
            of: #"[,;?]\s*(?:а|и)\s+(?=(?:(?:ты|вы|я|мы)\s+(?!нет\b)|(?:мог|могла|могли|можешь|можете|можно|был|была|были|приходилось|доводилось)\s+ли\s+(?:ты|вы|я|мы|мне|тебе|нам|вам)\b))"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
        let parts = coordinated.replacingOccurrences(
            of: #"(?:[,;?]\s*(?:а |и )?|\s+(?:и|а|или) )(?=(?:как\w*|где|когда|зачем|кто|что|кого|кому|кем|ч[её]м|чей|чья|ч[её]е|чьи|куда|откуда|почему|сколько|(?:у|в|во|к|на|из|о|от|по|с|для|за|под|до) (?:кого|кому|кем|что|ч[её]м|ка\w*|чего|сколько))\b)|\s+(?:и|или) (?=[a-z]{2,}\b|у |ее |домашн)"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\n").map(String.init)
        return parts
    }

    static func clauses(_ question: String) -> [String] {
        Array(allClauses(question).prefix(clauseLimit))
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
            priorSubject = proof.subject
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
            var candidates: [Hit] = []
            for (i, pair) in rows.enumerated() {
                let (record, draft) = pair, entry = index[i]
                guard checks.permits(entry), numbers.isEmpty || numbers.isSubset(of: entry.all) else { continue }
                if let target, draft.isTask {
                    guard let when = draft.booking?.start ?? draft.due, Schedule.day(when) == target else { continue }
                }
                let match = anchors.intersection(entry.all)
                let vector = dense[record.id] ?? 0
                let dated = target != nil && draft.isTask
                if !dated, !query.isSubset(of: generic), match.isSubset(of: generic), vector < 0.425 { continue }
                let semantic = vector >= bestVector - 0.01 && (vector >= 0.50 || vector >= 0.425 && gap > 0.08)
                guard !match.isEmpty || dated || semantic else { continue }
                if !dense.isEmpty, dense[record.id] != nil, vector < 0.32,
                   !dated, match.count < 2, !query.isSubset(of: match), !draft.isTask,
                   draft.sensitivity != .device && draft.kind != .hypothesis,
                   entry.topic.isDisjoint(with: match), entry.metadata.isDisjoint(with: match) { continue }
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
                candidates.append(Hit(record: record, data: draft, score: score, matched: match))
            }
            candidates.sort {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.record.updated != $1.record.updated { return $0.record.updated > $1.record.updated }
                return $0.record.id.uuidString < $1.record.id.uuidString
            }
            guard !candidates.isEmpty else { continue }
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
            guard let first = sufficient.first else { continue }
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
