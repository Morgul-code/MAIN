import Foundation
import MainDomain

/// Experimental, local-only evidence view. Not used by dialogue or providers.
/// Extracts a deliberately small, explicit grammar from live authorized facts;
/// absence of a parsed claim means unsupported, not a negative fact.
struct SourceClaimIndex {
    enum Relation: String, Equatable { case storage, mass, paidPrice, function }
    enum Actor: Equatable { case owner, ownerObject }
    enum Polarity: Equatable { case affirmative, negative }
    enum Actuality: Equatable { case asserted, intended }
    enum Temporal: Equatable { case current, past, unspecified }
    struct Claim: Equatable {
        let owner, recordID: UUID
        let revision: Int
        let range: NSRange
        let quote, subject, value: String
        let relation: Relation
        let actor: Actor
        let polarity: Polarity
        let actuality: Actuality
        let temporal: Temporal
    }
    enum Outcome: Equatable {
        case unsupported, absent, conflict([Claim]), proof([Claim])
    }
    private(set) var claims: [Claim] = []

    init(records: [Record], now: Date) {
        for (record, draft) in PersonalContext.authorizedRows(records, mode: .local, audience: nil, now: now)
            where draft.kind == .fact {
            claims += Self.extract(record, draft.text)
        }
    }

    // Unlike SearchTerms, no domain synonym clusters, token set, metadata,
    // or broad topical matching. Preserve meaningful word order and modifiers.
    private static func key(_ phrase: String) -> [String] {
        let cleaned = phrase.normalized.replacingOccurrences(of: #"^(?:мой|моя|мое|мои|свой|своя|свое|свои)\s+"#,
            with: "", options: .regularExpression)
        return cleaned.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { RussianInflection.key(String($0)) }
    }
    private static func capture(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.range == NSRange(text.startIndex..., in: text) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
    private static func validSubject(_ subject: String) -> Bool {
        !key(subject).isEmpty && subject.range(of: #"\b(?:и|с|для|из|на|в|у|о|это|его|ее|их|котор\w*)\b"#,
            options: [.regularExpression, .caseInsensitive]) == nil
    }
    private static let noun = #"([\p{L}\d-]+(?: [\p{L}\d-]+){0,5})"#
    private static let place = #"((?:в|во|на|под|у|возле|около|между|рядом с) [\p{L}\d-]+(?: [\p{L}\d-]+){0,5})"#
    private static let unsafe = #"\b(?:если|хотя|может|возможно|наверное|вероятно|или|либо|кроме|но|чтобы|потому|предположительно|неизвест\w*|примерно|около \d|не\s+(?!храню\b|держу\b)|когда|иногда|обычно|раньше|вчера|завтра|сегодня)\b"#
    private static func extract(_ record: Record, _ text: String) -> [Claim] {
        // Split only at actual sentence boundaries; preserve decimal values.
        // A semicolon or comma may introduce a qualification; the entire
        // unparsed clause is refused, rather than taking an isolated prefix.
        guard let regex = try? NSRegularExpression(pattern: #"[^\n]+?(?:[.!?](?=\s+|$)|(?=\n|$))"#) else { return [] }
        var result: [Claim] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let span = Range(match.range, in: text) else { continue }
            let quote = String(text[span])
            let raw = quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, !raw.contains("?"), !raw.contains("!"),
                  raw.range(of: unsafe, options: [.regularExpression, .caseInsensitive]) == nil else { continue }
            let body = raw.hasSuffix(".") ? String(raw.dropLast()) : raw
            func append(_ subject: String, _ relation: Relation, _ value: String,
                        _ actor: Actor = .owner, _ polarity: Polarity = .affirmative,
                        _ actuality: Actuality = .asserted, _ temporal: Temporal = .current) {
                guard validSubject(subject),
                      value.range(of: #"\b(?:и|или|либо|не|котор\w*)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return }
                result.append(Claim(owner: record.owner, recordID: record.id, revision: record.revision,
                    range: match.range, quote: quote, subject: subject, value: value,
                    relation: relation, actor: actor, polarity: polarity, actuality: actuality, temporal: temporal))
            }
            if let m = capture(#"Я (не )?(?:храню|держу) "# + noun + " " + place, body) {
                append(m[1], .storage, m[2], .owner, m[0].isEmpty ? .affirmative : .negative)
            } else if let m = capture(#"((?:Мой|Моя|Мое|Моё|Мои) [\p{L}\d-]+(?: [\p{L}\d-]+){0,4}) (?:лежит|лежат|хранится|хранятся|находится|находятся) "# + place, body) {
                append(m[0], .storage, m[1], .ownerObject)
            } else if let m = capture(#"Я планирую (?:хранить|держать) "# + noun + " " + place, body) {
                append(m[0], .storage, m[1], .owner, .affirmative, .intended)
            } else if let m = capture(#"((?:Мой|Моя|Мое|Моё|Мои) [\p{L}\d-]+(?: [\p{L}\d-]+){0,4}) весит (\d+(?:[.,]\d+)? (?:г|кг|грамм(?:а|ов)?|килограмм(?:а|ов)?))"#, body) {
                append(m[0], .mass, m[1], .ownerObject)
            } else if let m = capture(#"Я (?:купил|купила) "# + noun + #" за (\d+(?:[.,]\d+)? (?:рублей|рубля|рубль|руб\.?|₽))"#, body) {
                append(m[0], .paidPrice, m[1], .owner, .affirmative, .asserted, .past)
            } else if let m = capture(#"Для "# + noun + #" я (?:использую|применяю) "# + noun, body) {
                append(m[1], .function, m[0])
            } else if let m = capture(#"Я (?:использую|применяю) "# + noun + #" для "# + noun, body) {
                append(m[0], .function, m[1])
            }
        }
        return result
    }

    private static func actual(_ c: Claim) -> Bool { c.actuality == .asserted && c.polarity == .affirmative }
    private func answer(_ subject: String, _ relation: Relation) -> Outcome {
        let needed = Self.key(subject)
        guard Self.validSubject(subject) else { return .unsupported }
        let matching = claims.filter { $0.relation == relation && Self.key($0.subject) == needed && $0.actuality == .asserted }
        let positive = matching.filter(Self.actual)
        guard !positive.isEmpty else { return .absent }
        // Multiple different literal values or a negated same value require
        // clarification. Recency alone is not evidence that a fact is obsolete.
        let values = Set(positive.map { $0.value.normalized })
        if values.count > 1 || matching.contains(where: { $0.polarity == .negative && values.contains($0.value.normalized) }) {
            return .conflict(matching)
        }
        // Equivalent duplicate sources do not expand the context budget. Keep
        // a deterministic single source, no arbitrary chronology inference.
        return .proof([positive[0]])
    }

    func examine(_ question: String) -> Outcome {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = q.hasSuffix("?") ? String(q.dropLast()) : q
        if let m = Self.capture(#"Где я (?:храню|держу) (?:инструмент|устройство|приспособление) для "# + Self.noun, raw) {
            let purpose = Self.key(m[0])
            guard purpose.count >= 2 else { return .unsupported }
            let links = claims.filter { $0.relation == .function && Self.actual($0) && Self.key($0.value) == purpose }
            let names = Set(links.map { Self.key($0.subject) })
            guard let link = links.first else { return .absent }
            guard names.count == 1 else { return .conflict(links) }
            switch answer(link.subject, .storage) {
            case let .proof(property): return .proof([link] + property)
            case let .conflict(options): return .conflict([link] + options)
            default: return .absent // missing edge is never an answer
            }
        }
        let plans: [(String, Relation)] = [
            (#"Где я (?:храню|держу) "# + Self.noun, .storage),
            (#"Где (?:находится|лежит|хранится) ((?:мой|моя|мое|моё|мои) [\p{L}\d-]+(?: [\p{L}\d-]+){0,4})"#, .storage),
            (#"Сколько весит ((?:мой|моя|мое|моё|мои) [\p{L}\d-]+(?: [\p{L}\d-]+){0,4})"#, .mass),
            (#"Сколько я (?:заплатил|заплатила) за "# + Self.noun, .paidPrice),
            (#"Для чего я (?:использую|применяю) "# + Self.noun, .function)
        ]
        for (pattern, relation) in plans {
            if let m = Self.capture(pattern, raw) { return answer(m[0], relation) }
        }
        return .unsupported
    }

    // No old index can grant access. Recreate against the complete live
    // authorized scope (including newly visible competing claims). Require the
    // exact source, revision, quote, and decision to remain identical.
    static func revalidatedProof(_ original: [Claim], question: String,
                                 records: [Record], now: Date) -> [Claim]? {
        guard case let .proof(current) = Self(records: records, now: now).examine(question),
              current == original else { return nil }
        return current
    }
}
