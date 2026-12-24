import Foundation

/// A conservative verifier for explicit question slots. Relevance is not proof:
/// the subject and a value-bearing relation must coexist in an eligible record.
/// Unknown/free-form clauses retain the existing relevance path. The verifier
/// never grants permissions, invents facts, or calls a provider.
struct EvidenceSufficiency {
    enum Relation: Equatable {
        case attribute, age, temperature, brand, actor, donor, eventTime, location, capability, storage
    }
    let relation: Relation?
    let subject: Set<String>
    let explicitSubject: String?
    let refersBack: Bool
    private let valuePatterns: [String]
    private let relationPattern: String?

    private static let possessive = #"\b(?:мой|моя|мое|мои|моего|моей|мою|моих|моем|моим|моими|наш|наша|наше|наши|нашего|нашей|наших)\s+([^?!,;]+)"#
    private static let reference = #"\b(?:его|ее|их|она|он|они|этот|эта|это|эти|туда|там)\b"#
    private static let stop = SearchTerms.tokens("который который мне нужен какой размер марка бренд цвет температура возраст год вес объем цена срок модель имя любимый находиться сегодня завтра именно где когда купить покупать хранить подарок дарить храниться название называться уметь операция способность")
    private static let event = #"\b(?:собеседован\w*|интервью|экзамен\w*|зачет\w*|встреч\w*|созвон\w*|консультац\w*|тренировк\w*|заняти\w*|семинар\w*)\b"#
    private static let unknown = #"\b(?:неизвест\w*|не указан\w*|не указыва\w*|не записан\w*|не помню|не знаю|нет данных|без данных|без указания|не уточнен\w*|не сообщен\w*)\b"#
    private static let whereValue = #"\b(?:в|во|на|у|около|рядом с|возле|под|между|через|из)\s+(?!\d|рубл|минут|час|день|сумм|подарок|прошл|будущ|этом)[а-яa-z][а-яa-z-]+"#
    private static let timeValue = #"\b(?:[012]?\d:[0-5]\d|понедель\w*|вторник\w*|среду|средам|четверг\w*|пятниц\w*|суббот\w*|воскресен\w*|утром|вечером|завтра|сегодня|январ\w*|феврал\w*|март\w*|апрел\w*|мае|май|июн\w*|июл\w*|август\w*|сентябр\w*|октябр\w*|ноябр\w*|декабр\w*)\b"#

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        Intent.capture(pattern, text) != nil
    }
    private static func first(_ pattern: String, _ text: String) -> String? {
        Intent.capture(pattern, text)?.first
    }

    init(_ raw: String, inherited: Set<String> = []) {
        let q = raw.normalized
        refersBack = Self.matches(Self.reference, q)
        // Extract syntactic objects, not arbitrary top-ranked tokens. Only
        // explicit subjects are hard anchors; unparsed subjects stay unknown.
        var phrase = Self.first(Self.possessive, q)
        let actionObject = #"\b(?:храню|хранится|хранятся|купил[аи]?|покупаю|подарил[аи]?|подарили|вручил[аи]?|вручили)\s+(?:мне |нам |я )?([^?!,;]+)"#
        if phrase == nil { phrase = Self.first(actionObject, q) }
        if phrase == nil {
            phrase = Self.first(#"\b(?:цвет\w*|расцветк\w*|окраск\w*|марк\w*|бренд\w*|температур\w*|владелец|владелиц\w*|преподавател\w*|учител\w*)\s+([^?!,;]+)"#, q)
        }
        if phrase == nil {
            phrase = Self.first(Self.event + #"\s+(?:в|во|по|с|у|на)\s+([^?!,;]+)"#, q)
        }
        if let p = phrase {
            phrase = p.components(separatedBy: "?").first
        }
        let words = SearchTerms.tokens(phrase ?? "").subtracting(Self.stop)
        explicitSubject = words.isEmpty ? nil : phrase
        subject = words.isEmpty && refersBack ? inherited : words

        var r: Relation? = nil, patterns: [String] = [], predicate: String? = nil
        if Self.matches(#"\b(?:возраст\w*|сколько лет)\b"#, q) {
            r = .age; patterns = [#"\b\d{1,3}\s*(?:лет\b|года?\b)"#, #"\bвозраст\w*\s*(?:—|:|составляет)?\s*\d{1,3}\b"#]
        } else if Self.matches(#"\bтемператур\w*\b|сколько градусов"#, q) {
            r = .temperature; patterns = [#"[-+−]?\d+(?:[.,]\d+)?\s*(?:°\s*[сcf]?|градус\w*)"#]
        } else if Self.matches(#"\b(?:марк\w*|бренд\w*|фирм\w*|производител\w*)\b"#, q) {
            r = .brand; patterns = [#"\b(?:марк\w*|бренд\w*|фирм\w*|производител\w*)\s*(?:—|:|это)?\s+[а-яa-z0-9][а-яa-z0-9-]+"#, #"\b[a-z]{2,}(?:\s*\d+)\b"#]
        } else if Self.matches(#"\b(?:цвет\w*|расцветк\w*|окраск\w*)\b"#, q) {
            r = .attribute; patterns = [#"(?:красн|черн|бел[аыо]|зелен|голуб|оранж|желт|фиолет|розов|сер[аыоую]|син[ияеюь]|коричнев|бежев|бордов|бирюз|золотист|серебрист)"#]
        } else if Self.matches(#"\bкто\b.*(?:подарил|вручил)|от кого подарок"#, q) {
            r = .donor; predicate = #"подар|вручил"#
        } else if Self.matches(#"\bкто\b.*(?:владелец|владелиц|преподавател|учител|руководител|директор|начальник|тренер)"#, q) {
            r = .actor; predicate = #"владел|принадлеж|препода|учит|ведет|руковод|директор|начальник|тренер"#
            // A role word by itself is insufficient; require some stated binding.
            patterns = [#"(?:—|:|зовут|имя|принадлежит)\s*[а-яa-z][а-яa-z-]+"#, #"\b(?:преподает|ведет|руководит|владеет)\s+[а-яa-z][а-яa-z-]+"#]
        } else if Self.matches(#"\b(?:когда|во сколько|на какой день|на какую дату)\b"#, q), let e = Self.first("(" + Self.event + ")", q) {
            r = .eventTime; predicate = "\\b" + NSRegularExpression.escapedPattern(for: String(e.prefix(min(e.count, 6)))) + #"\w*\b"#
            // Meeting synonyms should not be made stricter by surface spelling.
            if Self.matches(#"собеседован|интервью"#, e) { predicate = #"собеседован|интервью"# }
            else if Self.matches(#"встреч|созвон|консультац"#, e) { predicate = #"встреч|созвон|консультац|планерк|совещан"# }
            patterns = [Self.timeValue, #"\b\d{1,2}[./-]\d{1,2}\b"#]
        } else if Self.matches(#"\bгде\b.*(?:хран|леж|держ|убира)"#, q) {
            r = .storage; predicate = #"хран|леж|держ|убира|полож"#; patterns = [Self.whereValue]
        } else if Self.matches(#"\bгде\b.*(?:купил|купила|покупаю|приобрел|приобрела)"#, q) {
            r = .location; predicate = #"куп|покуп|приобр"#; patterns = [Self.whereValue]
        } else if Self.matches(#"\b(?:умеет|способен|способна|поддерживает|может делать)\b"#, q) {
            r = .capability; predicate = #"уме|способ|поддерж|позвол|может|выполня"#
        }
        relation = r; valuePatterns = patterns; relationPattern = predicate
    }

    func permits(_ entry: SearchTerms, aliasSubject: Set<String> = []) -> Bool {
        guard let relation else { return true }
        let needed = aliasSubject.isEmpty ? subject : aliasSubject
        // Require value and subject in a common assertion span, not separate
        // unrelated sentences. Exact metadata dates belong to the same entry.
        let spans = entry.raw.replacingOccurrences(of: #"[.!?;]\s+"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
        return spans.contains { span in
            let terms = SearchTerms.tokens(span)
            if !needed.isEmpty && !needed.isSubset(of: terms.union(entry.topic)) { return false }
            if Self.matches(Self.unknown, span) { return false }
            if let relationPattern, !Self.matches(relationPattern, span) { return false }
            if valuePatterns.isEmpty { return true }
            let evidence = relation == .eventTime ? span + " " + entry.evidence.dropFirst(entry.raw.count) : span
            return valuePatterns.contains { Self.matches($0, evidence) }
        }
    }
}
