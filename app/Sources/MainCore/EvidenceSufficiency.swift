import Foundation

/// A conservative verifier for explicit question slots. Relevance is not proof:
/// the subject and a value-bearing relation must coexist in an eligible record.
/// Unknown/free-form clauses retain the existing relevance path. The verifier
/// never grants permissions, invents facts, or calls a provider.
struct EvidenceSufficiency {
    enum Relation: Equatable {
        case attribute, age, temperature, brand, actor, donor, eventTime, eventLocation, location, capability, storage, objectLocation
        case mass, duration, distance, volume, price, onset, restrictedCategory, cause, dimension, income, count, ownerTransaction, pastEvent, completedAction, currentUse, variety, provenance, databaseUse
        case size, breed, containedCount, material, negativeCause, servicePrice, purchasePrice, clubSupport, documentedActivity, scopedActivity
    }
    let relation: Relation?
    let subject: Set<String>
    let referent: Set<String>
    let explicitSubject: String?
    let refersBack: Bool
    private let valuePatterns: [String]
    private let relationPattern: String?
    private let ownerAction: String?
    private let materialActorSubject: Set<String>
    private let negativeCauseVerb: String?
    private let invertedCompletion: Bool
    private let invertedCompletionStem: String?
    private let servicePredicate: String?
    private let sportRoot: String?
    private let documentedActivity: ActivityProof?
    private let scopedActivity: ScopeProof?
    private let requiresFieldContext: Bool
    private let requiresPostHoliday: Bool

    private static let possessive = #"\b(?:мой|моя|мое|мои|моего|моей|мою|моих|моем|моим|моими|наш|наша|наше|наши|нашего|нашей|наших)\s+([^?!,;]+)"#
    private static let possessivePrefix = #"^(?:мой|моя|мое|мои|моего|моей|мою|моих|моем|моим|моими|наш|наша|наше|наши|нашего|нашей|наших|нашему|нашим|нашими|нашем|нашу)\s+"#
    private static let reference = #"\b(?:его|ее|их|она|он|они|этот|эта|это|эти|туда|там)\b"#
    private static let stop = SearchTerms.tokens("который который мне нужен какой размер марка бренд цвет температура возраст год вес объем цена срок модель имя любимый находиться сегодня завтра именно где когда купить покупать хранить подарок дарить храниться название называться уметь операция способность весить масса длиться продолжаться занимать стоимость стоить заплатить за цена объем вместимость емкость")
    // Distinguish units from arbitrary numerals and clock readings. Number
    // words include inflections used in ordinary Russian measurements.
    private static let number = #"(?:[-+−]?\d+(?:[.,]\d+)?|(?:минус |плюс )?(?:ноль|нул\w*|один|одна|одно|одну|два|две|двух|три|трех|четыре|четырех|пять|шесть|семь|восемь|девять|десять|(?:один|две|три|четыр|пят|шест|сем|восем|девят)надцать|двадцать|тридцать|сорок|пятьдесят|шестьдесят|семьдесят|восемьдесят|девяносто|сто|двести|триста|четыреста|полтора|полторы|тысяч\w*))"#
    private static func quantity(_ unit: String) -> String {
        #"(?<![\p{L}\d:])"# + number + #"(?:\s+"# + number + #")*\s*(?:"# + unit + #")(?![\p{L}\d])"#
    }
    private static let temporalHead = #"^(?:когда|во сколько|в котором часу|на какой день|в какой день|на какую дату|на какой месяц|в каком (?:году|месяце)|какого числа|с какого года)\b"#
    private static let event = #"\b(?:собеседован\w*|интервью|экзамен\w*|зачет\w*|встреч\w*|созвон\w*|консультац\w*|тренировк\w*|заняти\w*|семинар\w*|репетиц\w*|спектакл\w*|концерт\w*|лекци\w*|заседани\w*)\b"#
    private static let unknown = #"\b(?:неизвест\w*|не указан\w*|не указыва\w*|не записан\w*|не помню|не знаю|нет данных|без данных|без указания|не уточнен\w*|не сообщен\w*)\b"#
    private static let whereValue = #"\b(?:в|во|на|у|около|рядом с|возле|под|между|через|из)\s+(?!\d|рубл|минут|час|день|сумм|подарок|прошл|будущ|этом)[а-яa-z][а-яa-z-]+"#
    // A named event needs its own explicit venue, not a weekday or a
    // topical preposition ("на репетиции"). Prefer an unambiguous venue
    // noun or a literal location/address marker; unknown venues abstain.
    private static let venueValue = #"\b(?:в|во|на|у|около|рядом с|возле)\s+(?:(?:[а-яa-z-]+(?:ом|ем|ой|ых|их)|[а-яa-z-]+й)\s+){0,2}(?:(?:зал|спортзал|театр|клуб|кабинет|стадион|парк|офис|ресторан|центр|дом|корпус)(?:е|ах|у|а|ом)|библиотек(?:е|ах|у|и|ой)|аудитори(?:и|ях|ю|ей)|школ(?:е|ах|у|ы|ой)|площад(?:и|ях|ь|ью)|сцен(?:е|ах|у|ы|ой)|музе(?:е|ях|й|я)|кафе|студи(?:и|ях|ю|ей)|помещени(?:и|ях|е|я))\b"#
    private static let onset = #"\b(?:начал[аи]?|начина\w*|приступил[аи]?|стал[аи]? заниматься|впервые|с тех пор)\b"#
    // Match actual kinship noun forms; related prefixes such as тетрадь
    // and дедлайн are not human actors.
    private static let explicitlyOther = #"^(?:у )?(?:(?:мой|моя|мои|моего|моей|наш|наша|наши|нашего|нашей)\s+)?(?:друг(?:а|у|ом|е|и|ов)?|подруг(?:а|и|е|у|ой)?|знаком(?:ый|ая|ого|ой|ому)|(?:сосед|коллег|отец|мать|брат|сестр|бабуш|родител)\w*|дед(?:а|у|ом|е|ы|ов|ам|ами|ах|ушк(?:а|и|е|у|ой|ам|ами|ах))?|тет(?:я|и|е|ю|ей|ь|ям|ями|ях)|дяд(?:я|и|е|ю|ей|ь|ям|ями|ях))\b"#
    // A transaction's venue is not its time, price, discount or payment method.
    private static let purchasePlace = #"\b(?:в|во|на|у|через)\s+(?!(?:понедель\w*|вторник\w*|сред[уе]|четверг\w*|пятниц\w*|суббот\w*|воскресен\w*|январ\w*|феврал\w*|март\w*|апрел\w*|мае|май|июн\w*|июл\w*|август\w*|сентябр\w*|октябр\w*|ноябр\w*|декабр\w*|прошл\w*|будущ\w*|следующ\w*|прошедш\w*|день|дня|недел\w*|месяц\w*|году|сезон\w*|летом|зимой|осенью|весной|утром|вечером|ночью|час\w*|распродаж\w*|акци\w*|скидк\w*|рассроч\w*|кредит\w*|обмен\w*|долг\w*|рубл\w*|евро|доллар\w*)\b)[а-яa-z][а-яa-z-]+"#
    // Composition is not provenance, decoration, or a method of manufacture.
    // Material classes are recognized independently of the object vocabulary.
    private static let materialName = #"(?:дерев(?:а|есины|о)|дуба|сосны|березы|бука|ясеня|клена|ореха|бамбука|фанеры|дсп|мдф|металл(?:а)?|стали|сталь|железа|меди|латуни|бронзы|алюминия|титана|серебра|золота|чугуна|пластика|полимер(?:а)?|полиэстера|нейлона|акрил(?:а)?|силикона|резины|стекла|керамики|фарфор(?:а)?|глины|камня|гранита|мрамора|бетона|ткани|кожи|кожзам(?:а)?|хлопка|льна|шерсти|шелка|войлока|бумаги|картона|пробки|винила|углепластика|композита|пенопласта|полиуретана)"#
    private static let materialValue = #"^(?:[а-яa-z-]+(?:ого|его|ой|ей|ых|их)\s+){0,3}"# + materialName + #"\b"#
    private static let making = #"\b(?:сделал[аи]?|сделан[аоы]?|изготовил[аи]?|изготовлен[аоы]?|создал[аи]?|создан[аоы]?|собрал[аи]?|собран[аоы]?|выточил[аи]?|выточен[аоы]?|вырезал[аи]?|вырезан[аоы]?|сшил[аи]?|сшит[аоы]?|отлил[аи]?|отлит[аоы]?|слепил[аи]?|слеплен[аоы]?)\b"#
    private static func hasMaterial(_ span: String, subject: Set<String>, actor: Set<String>) -> Bool {
        guard !subject.isEmpty else { return false }
        // A material must belong to the requested object's noun phrase, rather
        // than another component that merely mentions it (phone case, cover).
        // When the maker verb is present, accept either subject–verb ordering.
        let origin = #"\bиз\s+"#
        guard let regex = try? NSRegularExpression(pattern: origin) else { return false }
        let matches = regex.matches(in: span, range: NSRange(span.startIndex..., in: span))
        for match in matches {
            guard let bounds = Range(match.range, in: span) else { continue }
            var object = String(span[..<bounds.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(span[bounds.upperBound...])
            guard Self.matches(materialValue, value), !Self.matches(#"\b(?:не|никогда|если|хочу|планиру\w*|собираюсь|возможно|наверное|может быть|покрыт\w*|обшит\w*|облицован\w*)\b"#, object) else { continue }
            if !actor.isEmpty && !Self.matches(making, object) { continue }
            object = object.replacingOccurrences(of: making, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\b(?:я|мы|сам|сама|самостоятельно|мой|моя|мое|мои|наш|наша|наше|наши)\b"#, with: " ", options: .regularExpression)
            let tokens = SearchTerms.tokens(object)
            if actor.isSubset(of: tokens), actor.isDisjoint(with: subject), tokens.subtracting(actor) == subject { return true }
        }
        return false
    }
    // A concrete placement may establish stored location even without the
    // word "храню". Require a physical container and the direct object;
    // do not infer location from a merely topical mention or investment.
    private static let placementVerb = #"\b(?:вложил[аи]?|поместил[аи]?|вставил[аи]?|убрал[аи]?)\b"#
    private static let physicalContainer = #"\b(?:в|во|на|под)\s+(?:[а-яa-z-]+(?:ую|юю|ый|ой|ую|ое|ее|ые|ие|ом|ем|ой|ей)\s+){0,3}(?:книг(?:у|е)|папк(?:у|е)|коробк(?:у|е)|короб(?:е)?|ящик(?:е)?|шкаф(?:у|е)?|пакет(?:е)?|сумк(?:у|е)|рюкзак(?:е)?|карман(?:е)?|кошелек|кошельк(?:е)|чехол|чехле|футляр(?:е)?|контейнер(?:е)?|конверт(?:е)?|шкатулк(?:у|е)|бан(?:ку|ке)|лоток|лотке|кассет(?:у|е)|пенал(?:е)?|полк(?:у|е)|стеллаж(?:е)?|сейф(?:е)?|альбом(?:е)?)\b"#
    private static func hasLiteralPlacement(_ statement: String, subject: Set<String>) -> Bool {
        guard !subject.isEmpty,
              !Self.matches(#"\b(?:забрал[аи]?|вынул[аи]?|вытащил[аи]?|переложил[аи]?|потерял[аи]?|выбросил[аи]?|перенес[л]?[аи]?|не (?:вложил[аи]?|поместил[аи]?|вставил[аи]?|убрал[аи]?))\b"#, statement) else { return false }
        let spans = statement.replacingOccurrences(of: #"[.!?;]\s+|,\s*(?:а|но|зато|однако|тогда как)\s+"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
        let verb = try! NSRegularExpression(pattern: placementVerb)
        let location = try! NSRegularExpression(pattern: physicalContainer)
        for span in spans {
            guard !Self.matches(explicitlyOther, span.trimmingCharacters(in: .whitespaces)),
                  !Self.matches(unknown, span),
                  !Self.matches(#"\b(?:если|хочу|планиру\w*|собираюсь|возможно|наверное|может быть)\b"#, span),
                  let action = verb.firstMatch(in: span, range: NSRange(span.startIndex..., in: span)),
                  let actionRange = Range(action.range, in: span) else { continue }
            let tail = String(span[actionRange.upperBound...])
            guard let place = location.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)),
                  let placeRange = Range(place.range, in: tail) else { continue }
            let direct = String(tail[..<placeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !direct.isEmpty {
                // Direct object needs an exact target; a phone near the keys
                // is no proof that the keys themselves were deposited there.
                if SearchTerms.tokens(direct) == subject { return true }
                continue
            }
            let prefix = String(span[..<actionRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            // Inverted object and explicit same-object conjunction: "key I
            // labeled and put ...". Only accept the first noun phrase before
            // a known inscription/organization action, or an exact prefix.
            let prior = Self.first(#"^([^,;]+?)\s+(?:я\s+)?(?:записал[аи]?|подписал[аи]?|пометил[аи]?|рассортировал[аи]?)\b"#, prefix)
            if SearchTerms.tokens(prior ?? prefix) == subject { return true }
        }
        return false
    }
    // A stated reason for another affirmative action does not explain an
    // explicitly negated action. Match the denied predicate, target and
    // reason in the same factual owner assertion. No model-generated proof.
    private static func deniedVerbKey(_ word: String) -> String {
        switch word {
        case "хочу", "хочешь", "хочет", "хотим", "хотите", "хотят": return "хотеть"
        case "могу", "можешь", "может", "можем", "можете", "могут": return "мочь"
        default: return RussianInflection.verbKey(word)
        }
    }
    private static func hasNegativeCause(_ span: String, verb: String, subject: Set<String>) -> Bool {
        let reason = #"\b(?:потому что|так как|поскольку|из-за|по причине|чтобы)\s+[^.!?;]+"#
        guard let regex = try? NSRegularExpression(pattern: reason),
              let match = regex.firstMatch(in: span, range: NSRange(span.startIndex..., in: span)),
              let bound = Range(match.range, in: span) else { return false }
        let assertion = String(span[..<bound.lowerBound])
        if Self.matches(#"\b(?:если|возможно|наверное|может быть|планиру\w*|собираюсь)\b"#, assertion) { return false }
        guard let denied = Self.first(#"\b(?:я|мы)\s+(?:так и |еще |уже |никогда |ни разу )?не\s+([а-я-]+)\b"#, assertion),
              deniedVerbKey(denied) == verb else { return false }
        return !subject.isEmpty && subject.isSubset(of: SearchTerms.tokens(assertion))
    }
    // A quoted service price is evidence for its own service, not an item
    // purchase or actual settlement. Map only explicit action families.
    private static let serviceActions: [(String, String)] = [
        (#"замен[аы]"#, #"замен(?:а|ы|у|е|ой|ить|ил[аи]?|ят|ит|ена|ены)"#),
        (#"ремонт"#, #"ремонт(?:а|у|ом|ировать|ировал[аи]?)?|отремонтир(?:овать|овал[аи]?|ует)|почини(?:ть|л[аи]?|т)"#),
        (#"установк[аи]"#, #"установ(?:ка|ки|ку|ке|ить|ил[аи]?|ят|ит|лена|лены)"#),
        (#"настройк[аи]"#, #"настро(?:йка|йки|йку|йке|ить|ил[аи]?|ят|ит|ена|ены)"#),
        (#"чистк[аи]"#, #"чист(?:ка|ки|ку|ке|ить|ил[аи]?)|почисти(?:ть|л[аи]?|т)"#),
        (#"диагностик[аи]"#, #"диагностик(?:а|и|у|е)|диагностир(?:овать|овал[аи]?)"#)
    ]
    private static func serviceObjectKeys(_ tokens: Set<String>) -> Set<String> {
        // Russian nouns such as ремешок / ремешка lose a fleeting vowel.
        // Limit this normalization to the service object, not global search.
        Set(tokens.map { token in
            if token.count >= 5 && (token.hasSuffix("ок") || token.hasSuffix("ек")) {
                return String(token.dropLast(2)) + "к"
            }
            return token
        })
    }
    func hasDirectSubject(_ entry: SearchTerms) -> Bool {
        if relation == .documentedActivity, let documentedActivity {
            return Self.hasDocumentedActivity(entry.statement, kind: documentedActivity)
        }
        if relation == .scopedActivity, let scopedActivity {
            return Self.matchesScopedSubject(entry.statement, subject: subject, kind: scopedActivity.kind)
        }
        if relation == .servicePrice {
            return Self.serviceObjectKeys(subject).isSubset(of: Self.serviceObjectKeys(entry.words))
        }
        return subject.isSubset(of: entry.words)
    }
    private static func hasServiceQuote(_ span: String, subject: Set<String>, service: String) -> Bool {
        let price = #"\b(?:за|стоит|стоил[аи]?|обойдется|обошл[ао]сь|оценил[аи]?|оценили|цен[аыу]|стоимость)\s*(?:—|:|=)?\s*"# + Self.quantity(#"руб(?:\.|л\w*)?|евро|доллар\w*|копе\w*|₽|€|\$"#)
        guard !subject.isEmpty,
              !Self.matches(#"\b(?:если|возможно|наверное|может быть|не (?:замен\w*|ремонт\w*|почин\w*|установ\w*|настро\w*|чист\w*|диагностир\w*))\b"#, span),
              let serviceRegex = try? NSRegularExpression(pattern: #"\b(?:"# + service + #")\b"#),
              let quoteRegex = try? NSRegularExpression(pattern: price) else { return false }
        let range = NSRange(span.startIndex..., in: span)
        for action in serviceRegex.matches(in: span, range: range) {
            guard let bounds = Range(action.range, in: span) else { continue }
            let tail = String(span[bounds.upperBound...])
            guard let quote = quoteRegex.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)),
                  let value = Range(quote.range, in: tail) else { continue }
            // Do not jump from a service to the price of an intervening
            // purchase / different action. Exact service object before quote.
            let object = String(tail[..<value.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.matches(#"\b(?:купил[аи]?|приобрел[аи]?|продал[аи]?|заказал[аи]?|доставк\w*|покупк\w*|а|но|или|и)\b"#, object) { continue }
            if Self.serviceObjectKeys(SearchTerms.tokens(object).subtracting(Self.stop)) == Self.serviceObjectKeys(subject) { return true }
        }
        return false
    }
    // A named sport club is supported by a first-person allegiance, not by
    // attending a nearby club. Do not infer the team from a generic activity.
    private static let sportKinds = ["хоккей", "футбол", "баскетбол", "волейбол", "гандбол", "регби"]
    private static func hasClubSupport(_ span: String, sport: String) -> Bool {
        let sportPattern = #"\b"# + NSRegularExpression.escapedPattern(for: sport) + #"\w*\b"#
        let action = #"\b(?:я (?:болею за|поддерживаю)|болею за|поддерживаю)\s+"#
        guard Self.matches(sportPattern, span),
              !Self.matches(#"\b(?:не (?:болею|поддерживаю)|если|возможно|наверное|планиру\w*|собираюсь)\b"#, span),
              let after = Self.first(action + #"([^.!?;,]+)"#, span) else { return false }
        // Explicit named club/team, not a bare category or pronoun.
        let name = #"\b(?:клуб|команд[ау])\s+[«\"]?(?!(?:этот|эту|какой-то|какую-то|местный|местную|любимый|любимую|из|в|на|по|неизвест\w*)\b)[а-яa-z0-9][а-яa-z0-9-]+"#
        return Self.matches(name, after)
    }
    private static func hasActualPurchasePrice(_ span: String, subject: Set<String>) -> Bool {
        let action = #"\b(?:я (?:уже )?(?:купил[аи]?|приобрел[аи]?)|(?:купил[аи]?|приобрел[аи]?) я)\b"#
        let amount = #"\bза\s+"# + Self.quantity(#"руб(?:\.|л\w*)?|евро|доллар\w*|копе\w*|₽|€|\$"#)
        guard !subject.isEmpty, subject.isSubset(of: SearchTerms.tokens(span)),
              !Self.matches(#"\b(?:если|хочу|планиру\w*|собираюсь|возможно|наверное|не (?:купил[аи]?|приобрел[аи]?))\b"#, span),
              let actionRE = try? NSRegularExpression(pattern: action),
              let amountRE = try? NSRegularExpression(pattern: amount),
              let matched = actionRE.firstMatch(in: span, range: NSRange(span.startIndex..., in: span)),
              let bounds = Range(matched.range, in: span) else { return false }
        let before = String(span[..<bounds.lowerBound]), after = String(span[bounds.upperBound...])
        guard let priced = amountRE.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)),
              let cost = Range(priced.range, in: after) else { return false }
        let object = String(after[..<cost.lowerBound])
        // The amount must be inside the actual purchase assertion, not a
        // later purchase of another article or unrelated payment.
        if Self.matches(#"\b(?:купил[аи]?|продал[аи]?|заплатил[аи]?|приобрел[аи]?|и)\b"#, object) { return false }
        // A noun mentioned in a separate clause is not the purchased article.
        // Accept a leading target noun phrase with optional descriptors;
        // inverted order is permitted only when no other direct object follows.
        func leadingSubject(_ phrase: String) -> Bool {
            var remaining = subject
            let pieces = phrase.split { !$0.isLetter && !$0.isNumber }
            for piece in pieces {
                let word = String(piece)
                let tokens = SearchTerms.tokens(word)
                let matched = remaining.intersection(tokens)
                if !matched.isEmpty {
                    remaining.subtract(matched)
                    if remaining.isEmpty { return true }
                    continue
                }
                if tokens.isEmpty || Self.matches(#"^[а-я-]+(?:ый|ая|ое|ые|ую|юю|ий|яя|ее|ие|ой|ей|ого|его|ому|ему|ых|их)$"#, word) ||
                    Self.matches(#"^(?:вчера|сегодня|недавно|позавчера)$"#, word) { continue }
                return false
            }
            return false
        }
        if leadingSubject(object) { return true }
        let afterObject = object.trimmingCharacters(in: .whitespacesAndNewlines)
        return (afterObject.isEmpty || Self.matches(#"^(?:в|во|на|у|через|вчера|сегодня|недавно|позавчера)\b"#, afterObject)) && leadingSubject(before)
    }
    // Two adjacent contrast clauses may share an explicit owner and referent.
    // Resolve only exact single-object bindings, never infer an arbitrary
    // generic object from topical similarity or an unrelated actor.
    private static func hasCarriedCompletion(_ statement: String, subject: Set<String>, stem: String) -> Bool {
        guard !subject.isEmpty else { return false }
        let action = NSRegularExpression.escapedPattern(for: stem) + #"(?:ла|ли|л)"#
        let sentences = statement.replacingOccurrences(of: #"[.!?;]\s+"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
        for sentence in sentences {
            let parts = sentence.replacingOccurrences(of: #",\s*(?:но|а|зато|однако)\s+"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
            guard parts.count == 2,
                  Self.matches(#"^я\s+"#, parts[0]),
                  !Self.matches(#"\b(?:если|хочу|планиру\w*|собираюсь|возможно|наверное|может быть)\b"#, sentence) else { continue }
            // The first clause identifies exactly one instrument through the
            // stated activity; the second may refer back using its class.
            let musical = Self.first(#"\b(?:игры|играть|играю) на\s+([^,;.!?]+)$"#, parts[0])
            // Otherwise a direct explicit receipt/selection identifies the
            // subject, with only a grammatical pronoun allowed thereafter.
            let direct = Self.first(#"^я (?:купил[аи]?|взял[аи]?|получил[аи]?|заказал[аи]?|нашел[аи]?|выбрал[аи]?)\s+([^,;.!?]+)$"#, parts[0])
            // A course subject can explicitly identify its exam in the
            // second clause. The second clause must actually state the exam
            // action; attending a course alone proves no exam completion.
            let examClass = SearchTerms.tokens("экзамен")
            let course = Self.first(#"\b(?:курсы|курс|занятия|обучение)\s+([^,;.!?]+)$"#, parts[0])
            let courseExam = subject.isSuperset(of: examClass) && course.map {
                !Self.matches(#"\b(?:и|или)\b"#, $0) && SearchTerms.tokens($0) == subject.subtracting(examClass)
            } == true
            var pronoun: String
            if courseExam { pronoun = #"(?:его|ее|их|экзамен)"# }
            else {
                guard let object = musical ?? direct, !Self.matches(#"\b(?:и|или)\b"#, object), SearchTerms.tokens(object) == subject else { continue }
                pronoun = musical == nil ? #"(?:его|ее|их)"# : #"(?:его|ее|их|инструмент)"#
            }
            let qualifier = #"(?:(?:еще|уже|пока|так и|ни разу|не)\s+)*"#
            let assertion = #"^(?:я\s+)?"# + pronoun + #"\s+"# + qualifier + action + #"[.!]?$"#
            let reversed = #"^(?:я\s+)?"# + qualifier + action + #"\s+"# + pronoun + #"[.!]?$"#
            if Self.matches(assertion, parts[1]) || Self.matches(reversed, parts[1]) { return true }
        }
        return false
    }
    // Closed activity claims: each one has a predicate, domain and literal
    // object/role proof. A semantically nearby topic is never admission.
    // These are generic activity questions, not named-entity lookups.
    private enum ActivityProof {
        case petFoodPreparation, researchDocumentation, literaryIllustration, learnedFencingDefense
        case protectiveObjectRestriction(String)
    }
    private static func activityRule(_ q: String) -> ActivityProof? {
        let pet = #"^(?:я|ты|вы)\s+(?:часто|регулярно|каждый день)\s+(?:готовлю|готовишь|готовите|подготавливаю|подготавливаешь)\s+(?:что-то|еду|корм|пищу)\s+для\s+(?:(?:своего|моего|домашнего)\s+)?(?:питомца|питомцев|животного)(?:\s+кроме воды)?\??$"#
        let research = #"^(?:я|ты|вы)\s+(?:когда-нибудь\s+)?(?:участвовал[аи]?|помогал[аи]?)\s+в\s+(?:подготовке|составлении|оформлении)\s+(?:документации|документов|отчетов|материалов)\s+(?:для|по)\s+(?:научного проекта|научного исследования|исследования)\??$"#
        let drawing = #"^(?:я|ты|вы)\s+(?:рисую|рисуешь|рисуете)\s+(?:что-то|что-нибудь)\s+связанн\w*\s+с\s+(?:книгами|литературой|рассказами|текстами)(?:\s+или совсем другое)?\??$"#
        let defense = #"^как\s+(?:я|ты|вы)\s+улуч(?:ш)?ил[аи]?\s+(?:свою\s+)?защит[уы]\s+на\s+(?:занятиях|тренировках)\s+по\s+фехтованию\??$"#
        if matches(pet, q) { return .petFoodPreparation }
        if matches(research, q) { return .researchDocumentation }
        if matches(drawing, q) { return .literaryIllustration }
        if matches(defense, q) { return .learnedFencingDefense }
        // A question about protection does not identify who "he/she" is.
        // An explicit restriction and its stated reason can still support
        // the why-question, without inventing the referent's identity.
        let avoidance = #"^почему (?:я|ты|вы) (?:избегаю|избегаешь|избегаете)\s+(?:(?:определенных|определенные|некоторых|некоторые|мелких|мелкие|опасных|опасные)\s+)?(?:предметов|предметы|вещей|вещи|игрушек|игрушки|деталей|детали)\s+"#
        let recipient = first(avoidance + #"(?:в|из)\s+(его|ее|их)\s+окружени\w*\??$"#, q)
            ?? first(avoidance + #"рядом с\s+(ним|ней|ними)\??$"#, q)
        if let recipient {
            switch recipient {
            case "его", "ним": return .protectiveObjectRestriction("male")
            case "ее", "ней": return .protectiveObjectRestriction("female")
            case "их", "ними": return .protectiveObjectRestriction("plural")
            default: break
            }
        }
        return nil
    }
    private static func hasDocumentedActivity(_ statement: String, kind: ActivityProof) -> Bool {
        let spans = statement.replacingOccurrences(
            of: #"[.!?;]\s+|,\s*(?:а|но|зато|однако|тогда как)\s+"#,
            with: "\n", options: .regularExpression).components(separatedBy: "\n")
        let uncertain = #"\b(?:если|хочу|планиру\w*|собираюсь|возможно|наверное|может быть|не (?:готов\w*|подготавлива\w*|нареза\w*|помог\w*|оформля\w*|составля\w*|писал[аи]?|рису\w*|увлека\w*|научил\w*|освоил[аи]?))\b"#
        let food = #"(?:корм\w*|ед[ау]|пищ\w*|сухофрукт\w*|фрукт\w*|овощ\w*|зерн\w*|семен\w*|морков\w*|яблок\w*|мяс\w*|лакомств\w*)"#
        let animal = #"(?:питом\w*|кот(?:а|у|ом)?|кошк\w*|собак\w*|попуг\w*|кролик\w*|хомяк\w*|морск\w* свинк\w*)"#
        let possessivePet = #"(?:мой|моя|моего|моей|моему|свой|своего|своей|своему)\s+"# + animal
        let frequency = #"\b(?:ежедневно|регулярно|часто|каждый день|каждое утро|каждый вечер|по утрам|по вечерам)\b"#
        let adverb = #"(?:(?:каждый день|каждое утро|каждый вечер|регулярно|ежедневно|часто|иногда|раньше)\s+)?"#
        for span in spans {
            let words = span.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !matches(explicitlyOther, words), !matches(unknown, words),
                  !matches(uncertain, words) else { continue }
            switch kind {
            case .petFoodPreparation:
                guard matches(frequency, words) else { continue }
                let preparation = #"\bя\s+"# + adverb + #"(?:готовлю|подготавливаю|нарезаю|смешиваю|отмеряю|раскладываю|готовил[аи]?|подготавливал[аи]?)\s+"#
                // Direct food-for-owned-pet assertion, or explicit causal
                // continuation of the unique owned animal's named food.
                let direct = preparation + food + #"\s+для\s+"# + possessivePet + #"\b"#
                let owned = #"\b(?:"# + possessivePet + "|" + animal + #"\s+(?:мой|моя))\b"#
                let feeding = #"\b(?:кормиться|кормится|ест|любит есть)\s+"# + food + #"\b"#
                let causal = #"\bпоэтому\s+"# + preparation + #"(?:их|его|ее)\b"#
                if matches(direct, words) || (matches(owned, words) && matches(feeding, words) && matches(causal, words)) { return true }
            case .researchDocumentation:
                let action = #"\b(?:я\s+"# + adverb + #"(?:помогал[аи]?\s+(?:оформлять|составлять|готовить|писать)|оформлял[аи]?|составлял[аи]?|готовил[аи]?|писал[аи]?)|оформляю|составляю|готовлю|пишу)\s+"#
                let document = #"(?:отчет\w*|протокол\w*|документ\w*|документаци\w*)\s+(?:по|для|об)\s+(?:исследован\w*|научн\w* проект\w*)\b"#
                if matches(action + document, words) { return true }
            case .literaryIllustration:
                let creator = #"\b(?:я\s+"# + adverb + #"(?:рисовал[аи]?|создавал[аи]?)|рисую|создаю|увлекаюсь\s+(?:рисованием|созданием))\s+"#
                let narrative = #"иллюстраци\w*\s+(?:к|для)\s+(?:сказк\w*|рассказ\w*|книг\w*|роман\w*|литературн\w* произведени\w*|текст\w*)\b"#
                if matches(creator + narrative, words) { return true }
            case .learnedFencingDefense:
                let learned = #"\bя\s+(?:научился|научилась|освоил[аи]?)\s+(?:правильно\s+)?(?:парировать|отбивать|отбить|поймать|блокировать)\s+(?:удар\w*|выпад\w*|атак\w*)"#
                if matches(#"\b(?:тренировк\w*|заняти\w*|фехтован\w*)\b"#, words),
                   matches(#"\b(?:фехтован\w*|шпаг\w*|рапир\w*|сабл\w*)\b"#, words),
                   matches(learned, words) { return true }
            case .protectiveObjectRestriction(let recipient):
                let pronouns: (dative: String, location: String, actor: String)
                switch recipient {
                case "male": pronouns = ("ему", "ним", "он")
                case "female": pronouns = ("ей", "ней", "она")
                case "plural": pronouns = ("им", "ними", "они")
                default: continue
                }
                let object = #"(?:[а-я-]+\s+){0,3}(?:игрушк\w*|предмет\w*|вещ\w*|детал\w*)\b"#
                let restriction = #"\b(?:я\s+)?(?:не даю\s+"# + pronouns.dative + #"\s+|не оставляю рядом с\s+"# + pronouns.location + #"\s+)"# + object
                let reason = #"\s*,?\s+(?:потому что|так как|поскольку|чтобы)\s+"# + pronouns.actor + #"\s+(?:(?:может|могут|не)\s+)?(?:(?:его|ее|их)\s+)?(?:проглот\w*|поран\w*|подав\w*|удар\w*|порез\w*|получ\w* травм\w*)\b"#
                if matches(restriction + reason, words) { return true }
            }
        }
        return false
    }
    // Named scopes are mandatory evidence, rather than a ranking hint.
    // Distinguish an activity, its object, and the requested kind of proof.
    private enum ScopeKind: Equatable { case careMethod, careCapability, careReflection, learningMethod, participation, viewing, appearance, preservation, speaking, deniedStorage }
    private struct ScopeProof { let kind: ScopeKind; let target: String }
    private static func scopeRule(_ q: String) -> ScopeProof? {
        let rules: [(ScopeKind, String)] = [
            (.careMethod, #"^как (?:я|ты|вы) ухажива(?:ю|ешь|ете) за\s+([^?!;]+)\??$"#),
            (.careCapability, #"^(?:я|ты|вы) уме(?:ю|ешь|ете) ухаживать за\s+([^?!,;]+?)(?:,?\s+чтобы[^?!;]+)?\??$"#),
            (.careReflection, #"^(?:я|ты|вы) часто дума(?:ю|ешь|ете) о том,?\s+как ухаживать за\s+([^?!;]+)\??$"#),
            (.learningMethod, #"^как (?:я|ты|вы) уч(?:усь|ишься|итесь) (?:читать|писать|говорить|распознавать)\s+([^?!,;]+?)(?:\s+в свободное время)?\??$"#),
            (.participation, #"^(?:я|ты|вы) (?:когда-нибудь |когда-то |когда либо )?(?:участвовал[аи]?|принимал[аи]? участие) в\s+((?:турнир\w*|соревнован\w*|чемпионат\w*|матч\w*)\s+[^?!,;]+)\??$"#),
            (.viewing, #"^(?:я|ты|вы) (?:когда-нибудь |когда-то )?(?:смотрел[аи]?|видел[аи]?|посмотрел[аи]?)\s+((?:[а-я-]+\s+)?(?:спектакль|фильм|представление|концерт)\b[^?!;]*)\??$"#),
            (.appearance, #"^(?:(?:ты не помнишь|я не помню),?\s+)?как выглядел[аио]?\s+(?:(?:та самая|тот самый|то самое)\s+)?([^?!;]+)\??$"#),
            (.preservation, #"^как (?:я|ты|вы) (?:сохранял[аи]?|хранил[аи]?|заготавливал[аи]?)\s+([^?!,;]+?)(?:,?\s+чтобы[^?!;]+)?\??$"#),
            (.speaking, #"^(?:я|ты|вы) (?:рассказывал[аи]?|выступал[аи]?) на\s+((?:заседани\w*|собрани\w*)\s+[^?!,;]+?)(?:\s+о[^?!;]+)?\??$"#),
            (.deniedStorage, #"^(?:я|ты|вы) не (?:хранил[аи]?|сохранял[аи]?)\s+([^?!,;]+?)\s+(?:из-за|по причине)[^?!;]+\??$"#)
        ]
        for (kind, pattern) in rules {
            if let target = first(pattern, q) {
                // Strip only explicit pronoun/determiners, not substantive scope.
                let cleaned = target.replacingOccurrences(of: #"^(?:какой-то|какую-то|какое-то|мой|моя|моего|моей|свой|своего|своей)\s+"#, with: "", options: .regularExpression)
                if !SearchTerms.tokens(cleaned).isEmpty { return ScopeProof(kind: kind, target: cleaned) }
            }
        }
        return nil
    }
    private static func matchesScopedSubject(_ words: String, subject: Set<String>, kind: ScopeKind) -> Bool {
        // A few standard Russian nouns have a fleeting vowel in the
        // oblique case. Keep this explicit and relation-local, not a global
        // derivational synonym capable of merging unrelated objects.
        func keys(_ values: Set<String>) -> Set<String> {
            Self.serviceObjectKeys(Set(values.map { value in
                switch value {
                case "ремень", "ремен", "ремн": return "ремн"
                case "камень", "камен", "камн": return "камн"
                default: return value
                }
            }))
        }
        if keys(subject).isSubset(of: keys(SearchTerms.tokens(words))) { return true }
        // A preservation activity can be about a recorded member of an
        // explicit food class. Distinct classes are never interchangeable.
        guard kind == .preservation else { return false }
        let classes: [(String, String)] = [
            ("овощи", #"\b(?:овощ\w*|лук\w*|морков\w*|огур\w*|помидор\w*|капуст\w*|картоф\w*|редис\w*)\b"#),
            ("ягоды", #"\b(?:ягод\w*|клубник\w*|малин\w*|черник\w*|смородин\w*|крыжовник\w*)\b"#),
            ("фрукты", #"\b(?:фрукт\w*|яблок\w*|груш\w*|персик\w*|абрикос\w*|слив[ауы]|апельсин\w*|мандарин\w*|банан\w*)\b"#)
        ]
        return classes.contains { subject == SearchTerms.tokens($0.0) && matches($0.1, words) }
    }
    private static func hasScopedActivity(_ span: String, kind: ScopeKind) -> Bool {
        let actualOwner = #"\b(?:я|мы)\s+(?:(?:часто|регулярно|иногда|обычно|каждый день|когда-то|вчера|недавно)\s+)?"#
        let care = #"(?:ухаживаю|ухаживал[аи]?|чищу|чистил[аи]?|очищаю|очищал[аи]?|мою|мыл[аи]?|протираю|протирал[аи]?|обрабатываю|обрабатывал[аи]?|смазываю|смазывал[аи]?|подстригаю|подстригал[аи]?|расчесываю|расчесывал[аи]?)"#
        let implicitCare = #"(?:чищу|очищаю|мою|протираю|обрабатываю|смазываю|подстригаю|расчесываю)"#
        let explicitMethod = #"(?:чищу|чистил[аи]?|очищаю|очищал[аи]?|мою|мыл[аи]?|протираю|протирал[аи]?|обрабатываю|обрабатывал[аи]?|смазываю|смазывал[аи]?|подстригаю|подстригал[аи]?|расчесываю|расчесывал[аи]?)"#
        if matches(explicitlyOther, span.trimmingCharacters(in: .whitespaces)) || matches(unknown, span) ||
            matches(#"\b(?:если|возможно|наверное|планиру\w*|собираюсь|не (?:уме\w*|уч\w*|смотр\w*|вид\w*|участв\w*|ухажива\w*|чищ\w*|мою|протира\w*|рассказы\w*|выступа\w*))\b"#, span) { return false }
        switch kind {
        case .careMethod:
            // Naming care alone is not a method; require the actual operation.
            return matches(actualOwner + explicitMethod + #"\b|\b"# + implicitCare + #"\b"#, span) ||
                matches(actualOwner + #"ухажива\w*[^.!?;]{0,80}(?:чищ\w*|мою|протира\w*|обрабатыва\w*|смазыва\w*|подстрига\w*|расчесыва\w*)\b"#, span)
        case .careCapability:
            return matches(actualOwner + care + #"\b|\b"# + implicitCare + #"\b|\b(?:я\s+)?умею\s+ухаживать\b"#, span)
        case .careReflection:
            return matches(#"\b(?:я\s+)?(?:часто|регулярно|каждый день)\s+(?:думаю|задумываюсь)\b"#, span) && matches(#"\b(?:уход\w*|ухажива\w*)\b"#, span)
        case .learningMethod:
            return matches(actualOwner + #"(?:учусь|изучаю|осваиваю|тренируюсь|учил[аи]?)\b|\b(?:учусь|изучаю|осваиваю|тренируюсь)\b"#, span) &&
                matches(#"\b(?:по учебник\w*|по карточк\w*|с преподавател\w*|на курс\w*|упражнен\w*|повторя\w*|практику\w*|трениру\w*|ежедневно)\b"#, span)
        case .participation:
            return matches(actualOwner + #"(?:участвовал[аи]?|принимал[аи]? участие|был[аи]? участником)\b"#, span)
        case .viewing:
            return matches(actualOwner + #"(?:смотрел[аи]?|посмотрел[аи]?|видел[аи]?)\b"#, span)
        case .appearance:
            return matches(#"\b(?:выглядел[аио]?|внешний вид|цвет|окрас\w*|обложк\w*|рисунок|узор|форм\w*|размер\w*|красн\w*|син\w*|черн\w*|бел\w*|зелен\w*|кругл\w*|квадратн\w*)\b"#, span)
        case .preservation:
            let direct = matches(actualOwner + #"(?:сохранял[аи]?|хранил[аи]?|заготовил[аи]?|заморозил[аи]?|поместил[аи]?|делал[аи]?)\b"#, span)
            let coordinated = matches(actualOwner + #"(?:выкопал[аи]?|собрал[аи]?|сорвал[аи]?|нарезал[аи]?|вымыл[аи]?|перебрал[аи]?)\s+[^,;.!?]{1,60}\s+и\s+(?:поместил[аи]?|заморозил[аи]?|заготовил[аи]?)\s+(?:его|ее|их)\b"#, span)
            return (direct || coordinated) && matches(#"\b(?:замороз\w*|хран\w*|заготов\w*|суш\w*|консерв\w*|в банках|в контейнер\w*|в холодильник\w*|в ящик\w*)\b"#, span)
        case .speaking:
            return matches(actualOwner + #"(?:рассказывал[аи]?|выступал[аи]?|говорил[аи]?)\b|\bмне пришлось выступать\b"#, span)
        case .deniedStorage:
            return matches(actualOwner + #"не (?:хранил[аи]?|сохранял[аи]?)\b"#, span) && matches(#"\b(?:потому что|так как|из-за|по причине|поскольку)\b"#, span)
        }
    }
    private static let timeValue = #"\b(?:[012]?\d:[0-5]\d|понедель\w*|вторник\w*|среду|средам|четверг\w*|пятниц\w*|суббот\w*|воскресен\w*|утром|вечером|завтра|сегодня|январ\w*|феврал\w*|март\w*|апрел\w*|мае|май|июн\w*|июл\w*|август\w*|сентябр\w*|октябр\w*|ноябр\w*|декабр\w*)\b"#

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        Intent.capture(pattern, text) != nil
    }
    private static func first(_ pattern: String, _ text: String) -> String? {
        Intent.capture(pattern, text)?.first
    }

    init(_ raw: String, inherited: Set<String> = []) {
        let q = raw.normalized
        documentedActivity = Self.activityRule(q)
        scopedActivity = Self.scopeRule(q)
        requiresFieldContext = Self.matches(#"\bв полевых условиях\b"#, q)
        requiresPostHoliday = Self.matches(#"\bпосле праздника\b"#, q)
        refersBack = Self.matches(Self.reference, q)
        ownerAction = Self.first(#"\bя (?:не )?([а-я-]+(?:у|ю|л|ла))\b"#, q).map(RussianInflection.verbKey)
        // Extract syntactic objects, not arbitrary top-ranked tokens. Only
        // explicit subjects are hard anchors; unparsed subjects stay unknown.
        let temporal = Self.matches(Self.temporalHead, q)
        let eventPlace = Intent.capture(#"^где (?:проходит|проходят|будет|состоится)?\s*("# + Self.event + #")(?:\s+([^?!,;]+))?\??$"#, q)
        let inverted = Intent.capture(#"^([а-я-]+?)(?:ла|ли|л)\s+ли\s+я\s+([^?!,;]+)\??$"#, q)
        invertedCompletion = inverted != nil
        invertedCompletionStem = inverted?.first
        let completed = Intent.capture(#"^(?:уже ли я|я уже)\s+([а-я-]+?)(?:ла|ли|л)\s+([^?!,;]+)\??$"#, q) ?? inverted
        let using = Intent.capture(#"^как(?:ой|ая|ое|ую|ие|им)\s+([^?!,;]+?)\s+я\s+(?:уже )?(использую|применяю|пользуюсь)\b(?:\s+([^?!,;]+))?"#, q)
        let playing = Intent.capture(#"^на как(?:ом|ой|их)\s+([^?!,;]+?)\s+я\s+уже\s+(играю)\b(?:\s+([^?!,;]+))?"#, q)
        let currentUse = using ?? playing
        let varietyQuery = Intent.capture(#"^как(?:ой|ого) сорт(?:а)?\s+([^?!,;]+?)(?:\s+я\s+(выращиваю|сажаю|развожу|люблю|предпочитаю)|\s+у меня(?:\s+растет)?)?\??$"#, q)
        let variety = varietyQuery?.first
        let databaseUse = currentUse.map { $0[1] == "использую" &&
            Self.matches(#"^(?:субд|базу данных|систему управления базами данных)$"#, $0[0]) &&
            !SearchTerms.tokens($0[2]).isEmpty } ?? false
        let sweetsPreference = Self.matches(#"^какие (?:сладости|десерты) (?:мне нравятся|я люблю|я предпочитаю)\b"#, q)
        let provenance = Self.first(#"^от кого у (?:меня|нас) ([^?!,;]+)"#, q)
        // A recipient-obligation question has an explicit object even when
        // the action's future recipient is the requested value. Carry that
        // object into a coordinated yes/no completion question.
        let recipientObject = Self.first(#"^кому (?:мне |нам )?(?:нужно|надо|следует) (?:отправить|передать|сдать|показать|направить|вернуть)\s+([^?!,;]+)\??$"#, q)
        let objectPlace = Self.first(#"^где (?:находится|находятся) (?:мой |моя |мое |мои )?([^?!,;]+)"#, q)
        // A past action asks for its own time, not any topical date.
        // Narrow explicit subject/recipient forms only; no inferred actor.
        let pastQuestion = q.trimmingCharacters(in: CharacterSet(charactersIn: "?"))
        let pronounPast = temporal ? Intent.capture(#"^когда (я|мне) (его|ее|их) ([а-я-]+?)(?:ла|ли|л)$"#, pastQuestion) : nil
        let past = temporal ? (Intent.capture(#"^когда (я|мне) ([а-я-]+?)(?:ла|ли|л)\s+([^?!,;]+)$"#, pastQuestion)
            ?? pronounPast.map { [$0[0], $0[2], $0[1]] }) : nil
        let eventValues: [String]
        if Self.matches(#"^(?:в каком году|с какого года)"#, q) {
            eventValues = [#"\b(?:19|20)\d{2}\b"#]
        } else if Self.matches(#"^(?:на какой месяц|в каком месяце)"#, q) {
            eventValues = [#"\b(?:январ\w*|феврал\w*|март\w*|апрел\w*|мае|май|июн\w*|июл\w*|август\w*|сентябр\w*|октябр\w*|ноябр\w*|декабр\w*)\b"#,
                           #"\b(?:19|20)\d{2}-\d{2}-\d{2}\b"#]
        } else if Self.matches(#"^(?:во сколько|в котором часу)"#, q) {
            eventValues = [#"[012]?\d:[0-5]\d"#,
                           #"\b(?:в|к)\s+"# + Self.number + #"\s*(?:час\w*|утра|вечера|дня|ночи)\b"#]
        } else {
            eventValues = [Self.timeValue, #"\b(?:19|20)\d{2}\b"#, #"\b\d{1,2}[./-]\d{1,2}\b"#]
        }
        let measured: [(Relation, String, String)] = [
            (.age, #"^(?:сколько лет|какого возраста|какой возраст|в каком возрасте)\b"#, #"лет|год(?:а|ов)?"#),
            (.temperature, #"^(?:(?:какая|каков[а]?) температур\w*|сколько градусов)\b"#, #"°\s*[сcf]?|градус\w*"#),
            (.mass, #"^(?:сколько вес\w*|какой вес|какова масса|сколько килограмм\w*)\b"#, #"кг|килограмм\w*|г|грамм\w*|тонн\w*"#),
            (.duration, #"^(?:сколько (?:минут|часов|секунд|времени)|сколько (?:занимает|занимают|длится|длилось|продолжается)|как долго|какая (?:длительность|продолжительность))\b"#, #"минут\w*|час(?:а|ов)?|секунд\w*|дне[йм]|день|дня|недел\w*|месяц\w*"#),
            (.distance, #"^(?:сколько (?:метров|километров)|какое расстояние)\b"#, #"км|километр\w*|метр\w*|м"#),
            (.dimension, #"^(?:(?:какая|каков[аы]?|какие) (?:длина|ширина|высота|толщина|габариты)|какой (?:длины|ширины|высоты|толщины))\b"#, #"мм|см|м|км|миллиметр\w*|сантиметр\w*|метр\w*|километр\w*|дюйм\w*"#),
            (.income, #"^(?:сколько (?:мне |я )?(?:платят|зарабатыва\w*|заработа\w*|получаю|получал[аи]?)|какую сумму (?:я )?заработа\w*|како\w* (?:доход|зарплата|оклад|гонорар))\b"#, #"руб(?:\.|л\w*)?|евро|доллар\w*|копе\w*|₽|€|\$"#),
            (.volume, #"^(?:како\w* (?:объем|вместимость|емкость)|сколько литров)\b"#, #"мл|литр\w*|л|гб|gb|тб|tb"#),
            (.price, #"^(?:сколько (?:я )?(?:сто(?:и|я)\w*|заплати\w*|отдал\w*|плачу|потрат\w*|денег)|как\w* (?:цен\w*|стоимост\w*)|во сколько (?:обош\w*|обход\w*)|почем)\b"#, #"руб(?:\.|л\w*)?|евро|доллар\w*|копе\w*|₽|€|\$"#)
        ]
        let measure = measured.first { Self.matches($0.1, q) }
        let purchasedObject = Self.first(#"^сколько стоил[аио]? (?:купленн(?:ый|ая|ое|ые)|приобретенн(?:ый|ая|ое|ые))\s+([^?!,;]+)\??$"#, q)
        let supportedClub = Intent.capture(#"^(?:за )?ка(?:кой|кую)\s+([а-я-]+)\s+(клуб|команду)\s+я\s+(?:поддерживаю|болею)\??$"#, q)
        sportRoot = supportedClub.flatMap { parts in Self.sportKinds.first(where: { parts[0].hasPrefix($0) }) }
        let servicePrice = Intent.capture(#"^(?:сколько стоит|какова стоимость|какая цена)\s+([а-я-]+)\s+([^?!,;]+)\??$"#, q)
        let serviceRule = servicePrice.flatMap { parts in
            Self.serviceActions.first { Self.matches("^" + $0.0 + "$", parts[0]) }
        }
        servicePredicate = serviceRule?.1

        // A property question names the object; the value is absent until a
        // literal composition assertion names both the same object and material.
        // This stricter assertion grammar is scoped to explicit owner-first-
        // person questions. Ambiguous second-person historical labels remain
        // on the legacy route, rather than silently re-identifying the owner.
        let negativeCause = Intent.capture(#"^почему (?:я|мы) не ([а-я-]+)\s+([^?!,;]+)\??$"#, q)
            ?? Intent.capture(#"^почему (?:ты|вы) не (хочешь|хотите|использовал[аи]?|используешь|используете|пользовался|пользовалась)\s+([^?!,;]+)\??$"#, q)
        negativeCauseVerb = negativeCause?.first.map(Self.deniedVerbKey)
        let materialObject = Self.first(#"^из (?:чего|какого материала) (?:сделан[аоы]?|изготовлен[аоы]?|создан[аоы]?|сшит[аоы]?|собран[аоы]?)\s+([^?!,;]+)\??$"#, q)
            ?? Self.first(#"^какой материал у\s+([^?!,;]+)\??$"#, q)
        let materialActor = Intent.capture(#"^какой материал использовал[аи]?\s+([^?!,;]+?)\s+для (?:создания|изготовления)\s+([^?!,;]+)\??$"#, q)
        materialActorSubject = SearchTerms.tokens(materialActor?.first ?? "")
        let sizeObject = Self.first(#"^(?:какого размера|какой размер)\s+([^?!,;]+?)(?:\s+я\s+(?:ношу|выбрал[аи]?|купил[аи]?))?\??$"#, q)
        let breedObject = Self.first(#"^(?:какой породы|какую породу)\s+([^?!,;]+?)(?:\s+я\s+(?:(?:в итоге|уже) )?(?:выбрал[аи]?|завел[аи]?|купил[аи]?))?\??$"#, q)
        // When the quantity is a count of physical units inside something,
        // require the counted noun AND the requested container/subject.
        let contained = measure == nil ? Intent.capture(#"^сколько ([\p{L}-]+) (?:в|на) ([^?!,;]+)\??$"#, q) : nil
        let countObject = Self.first(#"^сколько у (?:меня|нас) ([^?!,;]+)"#, q)
            ?? Self.first(#"^сколько ([^?!,;]+?) у (?:меня|нас)\??$"#, q)
        let cause = Self.matches(#"^(?:почему|по какой причине|из-за чего)\b"#, q)
        let categoryQuery = Intent.capture(#"^что (?:я )?(выращива\w*|готовл\w*|ем|покупа\w*|собира\w*) из ([а-я-]+)"#, q)
        // A generic "what goods" query asks for a transaction object, not
        // a literal word "goods". Preserve an explicitly named venue.
        let broadTransaction = Intent.capture(#"^(?:что|какие (?:товары|вещи|предметы)|какую продукцию) я (продаю|покупаю)(?: (?:на|в|через) ([^?!,;]+))?\??$"#, q)
        let transaction = broadTransaction.map { [$0[1], $0[0]] }
            ?? Intent.capture(#"^ка(?:кие|кую|кой|кое)\s+([^?!,;]+?)\s+я (продаю|продал[аи]?|покупаю|купил[аи]?|приобрел[аи]?)\b"#, q)
        let materialSubject: String? = materialObject ?? materialActor?.last
        let priceSubject: String? = purchasedObject ?? (serviceRule == nil ? nil : servicePrice?.last)
        let propertySubject: String? = priceSubject ?? materialSubject ?? sizeObject ?? breedObject
        let objectSubject: String? = contained?.last ?? countObject ?? transaction?.first
        let fallbackSubject: String? = Self.first(Self.possessive, q) ?? past?.last ?? objectPlace ?? eventPlace?.last
        var phrase: String? = scopedActivity?.target ?? recipientObject ?? negativeCause?.last ?? propertySubject ?? objectSubject ?? fallbackSubject
        if let sportRoot { phrase = sportRoot }
        if let completed { phrase = completed.last }
        if let currentUse { phrase = databaseUse ? currentUse[2] : currentUse[0] + " " + currentUse[2] }
        if let variety { phrase = variety }
        if let provenance { phrase = provenance }
        if phrase == nil, let measure, [.mass, .volume, .price, .temperature, .dimension].contains(measure.0) {
            phrase = Self.first(measure.1 + #"\s*(?:у |в |за |моего |моей )?([^?!,;]+)"#, q)
        }
        if phrase == nil, measure?.0 == .income {
            // Only a named occupation after the hourly-work template is
            // an explicit subject; "за час" alone is not a profession.
            phrase = Self.first(#"\bза (?:один )?час работы (?:в качестве )?([^?!,;]+)"#, q)
        }
        if phrase == nil, measure?.0 == .duration {
            phrase = Self.first(#"\b(?:длится|продолжается|занимает)\s+([^?!,;]+)"#, q)
        }
        if phrase == nil, temporal && Self.matches(Self.onset,q) {
            phrase = Self.first(Self.onset + #"\s+(?:заниматься |изучать |посещать |ходить на |учить )?([^?!,;]+)"#, q)
        }
        let actionObject = #"\b(?:храню|хранится|хранятся|лежит|лежат|держу|купил[аи]?|покупаю|подарил[аи]?|подарили|вручил[аи]?|вручили)\s+(?:мне |нам |я )?([^?!,;]+)"#
        if phrase == nil { phrase = Self.first(actionObject, q) }
        if phrase == nil {
            phrase = Self.first(#"\b(?:цвет\w*|расцветк\w*|окраск\w*|марк\w*|бренд\w*|температур\w*|владелец|владелиц\w*|преподавател\w*|учител\w*)\s+([^?!,;]+)"#, q)
        }
        if phrase == nil {
            phrase = Self.first(Self.event + #"\s+(?:в|во|по|с|у|на)\s+([^?!,;]+)"#, q)
        }
        if phrase == nil, temporal {
            phrase = Self.first(Self.event + #"\s+([^?!,;]+)"#, q)
        }
        if let p = phrase {
            phrase = p.components(separatedBy: "?").first
        }
        // Possessive adjectives describe ownership, not a second subject.
        // Normalize them only for the new literal slots before tokenization,
        // where a genitive (e.g. "моей") otherwise survives as a noun key.
        if scopedActivity != nil || purchasedObject != nil || serviceRule != nil || negativeCause != nil || materialObject != nil || materialActor != nil || sizeObject != nil || breedObject != nil || contained != nil {
            phrase = phrase?.replacingOccurrences(of: Self.possessivePrefix, with: "", options: .regularExpression)
        }
        let words = SearchTerms.tokens(phrase ?? "").subtracting(Self.stop)
        explicitSubject = words.isEmpty ? nil : phrase
        subject = words.isEmpty && refersBack ? inherited : words
        // A transfer question requires the full event (object + destination),
        // but a later pronoun refers to the transferred object, not the venue.
        // Only split an explicit singular direct object of a known transfer.
        if let past, past.count == 3, past[0] == "я",
           Self.matches(#"^(?:отда|отправи|сда|забра|верну|переда|получи)$"#, past[1]),
           let object = Self.first(#"^([^?!,;]+?)\s+(?:в|во|на|для|из|от|к|ко)\s+[^?!,;]+$"#, past[2]),
           !Self.matches(#"\b(?:и|или)\b"#, object) {
            let core = SearchTerms.tokens(object).subtracting(Self.stop)
            referent = core.isEmpty ? subject : core
        } else if let negativeCause, let phrase = negativeCause.last,
                  let object = Self.first(#"^([^?!,;]+?)\s+(?:в|на)\s+"# + Self.timeValue + #"\??$"#, phrase) {
            let core = SearchTerms.tokens(object).subtracting(Self.stop)
            referent = core.isEmpty ? subject : core
        } else { referent = subject }


        var r: Relation? = nil, patterns: [String] = [], predicate: String? = nil
        if temporal && Self.matches(Self.onset, q) {
            r = .onset; predicate = Self.onset
            patterns = eventValues
        } else if let past, past.count == 3, past[0] == "я" || ["подар", "вруч"].contains(where: past[1].hasPrefix) {
            r = .pastEvent
            let action = NSRegularExpression.escapedPattern(for: past[1]) + #"(?:ла|ли|л)\b"#
            let actor = past[0]
            predicate = #"\b(?:"# + actor + " " + action +
                "|" + action + " " + actor + ")"
            patterns = eventValues
        } else if temporal, let e = Self.first("(" + Self.event + ")", q) {
            // Match inflection-invariant event stems rather than an arbitrary
            // six-character slice that may include a declension ending.
            let stems = ["экзамен", "зачет", "тренировк", "заняти", "семинар", "репетиц",
                         "спектакл", "концерт", "лекци", "заседани"]
            let stem = stems.first(where: e.hasPrefix) ?? RussianInflection.key(e)
            r = .eventTime; predicate = "\\b" + NSRegularExpression.escapedPattern(for: stem) + #"\w*\b"#
            if Self.matches(#"собеседован|интервью"#, e) { predicate = #"собеседован|интервью"# }
            else if Self.matches(#"встреч|созвон|консультац"#, e) { predicate = #"встреч|созвон|консультац|планерк|совещан"# }
            patterns = eventValues
        } else if let eventPlace, let eventName = eventPlace.first {
            let stems = ["экзамен", "зачет", "тренировк", "заняти", "семинар", "репетиц",
                         "спектакл", "концерт", "лекци", "заседани"]
            let stem = stems.first(where: eventName.hasPrefix) ?? RussianInflection.key(eventName)
            r = .eventLocation
            predicate = "\\b" + NSRegularExpression.escapedPattern(for: stem) + #"\w*\b"#
            if Self.matches(#"собеседован|интервью"#, eventName) { predicate = #"собеседован|интервью"# }
            else if Self.matches(#"встреч|созвон|консультац"#, eventName) { predicate = #"встреч|созвон|консультац|планерк|совещан"# }
            patterns = [Self.venueValue, #"\b(?:место проведения|адрес)\s*(?:—|:)\s*[а-яa-z0-9][а-яa-z0-9-]+"#]
        } else if purchasedObject != nil {
            r = .purchasePrice
        } else if sportRoot != nil {
            r = .clubSupport
        } else if servicePredicate != nil {
            r = .servicePrice
        } else if let measure {
            r = measure.0; patterns = [Self.quantity(measure.2)]
            if r == .duration && Self.matches(#"^сколько (?:занимает|занимают|длится|длилось|продолжается)\b"#, q) {
                predicate = #"\b(?:занима\w*|занял[аи]?|длит\w*|длил\w*|продолжа\w*|отнима\w*)\b"#
            }
            if r == .age {
                patterns.append(#"\bвозраст\w*\s*(?:—|:|составляет)?\s*"# + Self.number + #"\b"#)
            }
            if r == .price { patterns.append(#"\bбесплат\w*\b"#) }
            if r == .income {
                predicate = #"мне плат\w*|мне заплат\w*|заработ\w*|зарплат\w*|оклад\w*|доход\w*|гонорар\w*|оплата за|без оплаты|волонтер\w*|\bя получал[аи]?\b|\bполучаю\b"#
                patterns.append(#"\b(?:бесплат\w*|без оплаты|не платят)\b"#)
            }
        } else if materialObject != nil || materialActor != nil {
            r = .material
        } else if let contained, let noun = contained.first, !subject.isEmpty {
            r = .containedCount
            let root = NSRegularExpression.escapedPattern(for: RussianInflection.key(noun))
            // A cardinal count is not a page index ("на 20 странице",
            // "страница 20"). Allow common count noun inflections and require
            // an explicit total marker when the numeral follows the noun.
            let unit = "(?:" + NSRegularExpression.escapedPattern(for: noun) + "|" + root + #"(?:а|я|ы|и|о|ов|ев|ей|ьев|ек|ок)?)"#
            patterns = [Self.quantity(unit), #"\b"# + unit + #"\s+всего\s+"# + Self.number + #"\b"#]
        } else if sizeObject != nil {
            r = .size
            // Explicit standard size, not an arbitrary number such as a
            // price, date or stock count. Dimensions need physical units.
            let value = #"(?:\d{1,3}|(?:xxs|xs|s|m|l|xl|xxl|xxxl|хс|с|м|л|хл|ххл))"#
            let end = #"(?![\p{L}\d]|[.,]\d|\s*(?:руб\w*|евро|доллар\w*|₽|%|час\w*|минут\w*|дне\w*|год\w*))"#
            patterns = [#"\bразмер(?:а)?\s*(?:—|:|=)?\s*"# + value + end,
                        #"\b"# + value + #"(?:-го)?\s+размер(?:а)?\b"#,
                        #"\bразмер(?:а)?\s*(?:—|:)?\s*(?:маленьк\w*|больш\w*|средн\w*|крупн\w*|огромн\w*)\b"#,
                        #"\b(?:длин\w*|ширин\w*|высот\w*|толщин\w*|габарит\w*|размер\w*)\s*(?:—|:|составляет)?\s*"# + Self.quantity(#"мм|см|м|миллиметр\w*|сантиметр\w*|метр\w*|дюйм\w*"#)]
        } else if breedObject != nil {
            r = .breed
            let named = #"(?!(?:не|неизвест\w*|неопредел\w*|какой|указан\w*|записан\w*|выбран\w*|будет|пока|еще|выбира\w*|планир\w*)\b)[а-яa-z][а-яa-z-]+\b"#
            patterns = [#"\bпороды\s+"# + named, #"\bпорода(?:\s+[а-яa-z-]+){0,3}\s*(?:—|:)\s*"# + named]
        } else if let countObject, let noun = countObject.split(separator: " ").last {
            r = .count
            let root = RussianInflection.key(String(noun))
            // Genitive plural -ек/-ок may contain a fleeting vowel (ложек /
            // ложки). Keep this local to a numeric noun phrase, not retrieval.
            var forms = [root]
            if root.count >= 5 && (root.hasSuffix("ек") || root.hasSuffix("ок")) {
                forms.append(String(root.dropLast(2)) + "к")
            }
            let nounPattern = "(?:" + forms.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + #")\w*"#
            let modifiers = countObject.split(separator: " ").dropLast().map {
                NSRegularExpression.escapedPattern(for: RussianInflection.key(String($0))) + #"\w*\s+"#
            }.joined()
            let unit = modifiers + nounPattern
            patterns = [Self.quantity(unit),
                        #"\b"# + unit + #"\s+(?:у меня |у нас |всего |— |: )?"# + Self.number + #"\b"#]
        } else if let transaction, transaction.count == 2 {
            r = .ownerTransaction
            // A familiar product or venue is not proof of buying/selling it.
            // These are direction-sensitive verbs; never treat sell as buy.
            if broadTransaction != nil {
                // A stated first-person predicate alone or a venue is not
                // an object. Accept a direct following content phrase only.
                patterns = [#"\b"# + NSRegularExpression.escapedPattern(for: transaction[1]) +
                    #"\s+(?!(?:на|в|во|у|по|через|для|с|от|к|обычно|часто|редко|иногда|много|мало|сегодня|завтра|сейчас|всегда|ничего|что-то|кое-что)\b)[а-яa-z][а-яa-z-]+\b"#]
            }
            switch transaction[1] {
            case "продаю": predicate = #"\bпродаю\b"#
            case "покупаю": predicate = #"\bпокупаю\b"#
            default:
                // Past tense does not encode first person. Require owner
                // pronoun with the predicate (possibly after the verb).
                let verb = transaction[1].hasPrefix("прод") ? "продал[аи]?" : "(?:купил[аи]?|приобрел[аи]?)"
                predicate = #"\b(?:я "# + verb + "|" + verb + #" я)\b"#
            }
        } else if provenance != nil {
            r = .provenance
            // A provenance question is not necessarily a gift: direct receipt,
            // inheritance and purchase are distinct supported relations.
        } else if let completed {
            r = .completedAction
            let action = NSRegularExpression.escapedPattern(for: completed[0]) + #"(?:ла|ли|л)\b"#
            predicate = #"\b(?:я (?:(?:уже|еще|пока|не) )*"# + action + "|" + action + #" я)\b"#
        } else if databaseUse {
            r = .databaseUse
            // A named DBMS can instantiate the class without spelling
            // out its generic noun. Require an actual use assertion in
            // the named project and an explicit database product name.
            predicate = #"\b(?:использую|используется|применяю|применяется)\b"#
            patterns = [#"\b(?:postgresql|postgres|mysql|mariadb|sqlite|oracle database|sql server|mongodb|redis|cockroachdb|mssql|clickhouse|firebird|duckdb|cassandra|couchdb)\b"#]
        } else if let currentUse {
            r = .currentUse
            let action = NSRegularExpression.escapedPattern(for: currentUse[1])
            predicate = "\\b" + action + #"\b"#
            // Actual first-person work in a named digital tool is a
            // direct use assertion, not a derivational topic guess.
            if currentUse[1] == "использую",
               Self.matches(#"\b(?:редактор\w*|программ\w*|приложени\w*|браузер\w*|сред[ау] разработки)\b"#, currentUse[0]) {
                predicate = (predicate ?? "") + #"|\bработаю (?:в|на|с)\b"#
            }
        } else if let variety, let plant = variety.split(separator: " ").last {
            r = .variety
            if let action = varietyQuery?.last, ["люблю", "предпочитаю"].contains(action) {
                predicate = #"\b(?:любим\w*|люблю|предпочитаю|нравится|нравятся)\b"#
            } else if let action = varietyQuery?.last, !action.isEmpty {
                predicate = #"\b(?:выращиваю|сажаю|развожу|у меня раст\w*)\b"#
            }
            let root = NSRegularExpression.escapedPattern(for: RussianInflection.key(String(plant)))
            let value = #"(?!(?:не|неизвест\w*|неопредел\w*|какой|указан\w*|записан\w*|выбран\w*|будет)\b)[а-яa-z][а-яa-z-]+\b"#
            patterns = [#"\b"# + root + #"\w*\s+сорта\s+"# + value,
                        #"\bсорт\s+"# + root + #"\w*\s*(?:—|:)\s*"# + value]
        } else if sweetsPreference {
            r = .restrictedCategory
            predicate = #"\b(?:мне нрав[ия]тся|я люблю|я предпочитаю|мой любимый|мои любимые|моя любимая|мое любимое)\b"#
            patterns = [#"\b(?:десерт\w*|сладост\w*|пирог\w*|торт\w*|пирож\w*|морожен\w*|булоч\w*|печень\w*|цукат\w*|шоколад\w*|конфет\w*|мармелад\w*|зефир\w*|пастил\w*|леденц\w*|пахлав\w*|халв\w*)\b"#]
        } else if negativeCauseVerb != nil {
            r = .negativeCause
        } else if scopedActivity != nil {
            r = .scopedActivity
        } else if documentedActivity != nil {
            r = .documentedActivity
        } else if cause {
            r = .cause
            patterns = [#"\b(?:потому что|так как|поскольку|из-за|по причине|причина|чтобы|поэтому)\b"#]
        } else if let categoryQuery, categoryQuery.count == 2 {
            let category = categoryQuery[1]
            r = .restrictedCategory
            let action = categoryQuery[0]
            if action.hasPrefix("выращива") { predicate = #"выращива|вырастил"# }
            else if action.hasPrefix("готовл") { predicate = #"готов|приготавл"# }
            else if action == "ем" { predicate = #"\bем\b|едим|куша|съеда"# }
            else if action.hasPrefix("покупа") { predicate = #"покуп|купил|приобр"# }
            else if action.hasPrefix("собира") { predicate = #"собира|собрал"# }
            // A restricted class needs explicit category evidence or an
            // unambiguous common member; do not infer from generic similarity.
            let classes = [
                "фрукт": #"\b(?:фрукт\w*|яблок\w*|груш\w*|персик\w*|абрикос\w*|слив[ауы]|апельсин\w*|мандарин\w*|банан\w*|гранат\w*)\b"#,
                "овощ": #"\b(?:овощ\w*|морков\w*|огур\w*|помидор\w*|капуст\w*|картоф\w*|редис\w*)\b"#,
                "ягод": #"\b(?:ягод\w*|клубник\w*|малин\w*|черник\w*|смородин\w*|крыжовник\w*)\b"#
            ]
            patterns = [classes.first(where: { category.hasPrefix($0.key) })?.value ?? ("\\b" + NSRegularExpression.escapedPattern(for: RussianInflection.key(category)) + #"\w*\b"#)]
        } else if !temporal && Self.matches(#"^(?:как\w* (?:у |мо\w+ )?(?:марк\w*|бренд\w*|фирм\w*|производител\w*)|кто производител\w*)\b"#, q) {
            r = .brand; patterns = [#"\b(?:марк\w*|бренд\w*|фирм\w*|производител\w*)\s*(?:—|:|это)?\s+[а-яa-z0-9][а-яa-z0-9-]+"#, #"\b[a-z]{2,}(?:\s*\d+)\b"#]
        } else if !temporal && Self.matches(#"\b(?:цвет\w*|расцветк\w*|окраск\w*)\b"#, q) {
            r = .attribute; patterns = [#"(?:красн|черн|бел[аыо]|зелен|голуб|оранж|желт|фиолет|лилов|сиренев|пурпур|малинов|багров|розов|сер[аыоую]|син[ияеюь]|коричнев|бежев|бордов|бирюз|золотист|серебрист)"#]
        } else if Self.matches(#"\bкто\b.*(?:подарил|вручил)|от кого подарок"#, q) {
            r = .donor; predicate = #"подар|вручил"#
        } else if Self.matches(#"\bкто\b.*(?:владелец|владелиц|преподавател|учител|руководител|директор|начальник|тренер)"#, q) {
            r = .actor; predicate = #"владел|принадлеж|препода|учит|ведет|руковод|директор|начальник|тренер"#
            // A role word by itself is insufficient; require some stated binding.
            patterns = [#"(?:—|:|зовут|имя|принадлежит)\s*[а-яa-z][а-яa-z-]+"#, #"\b(?:преподает|ведет|руководит|владеет)\s+[а-яa-z][а-яa-z-]+"#]
        } else if objectPlace != nil {
            r = .objectLocation; predicate = #"хран|леж|держ|убира|полож|наход|стои|стоят|располож"#
            patterns = [#"\b(?:в|во|на|у|около|рядом с|возле|под|между|из)\s+(?!понедель|вторник|сред[уе]|четверг|пятниц|суббот|воскресен|январ|феврал|март|апрел|мае|июн|июл|август|сентябр|октябр|ноябр|декабр|прошл|будущ|рубл|минут|час|день|этом)[а-яa-z][а-яa-z-]+"#]
        } else if Self.matches(#"\bгде\b.*(?:хран|леж|держ|убира)"#, q) {
            r = .storage; predicate = #"хран|леж|держ|убира|полож"#; patterns = [Self.whereValue]
        } else if Self.matches(#"\bгде\b.*(?:купил|купила|покупаю|приобрел|приобрела)"#, q) {
            r = .location
            predicate = #"\b(?:я (?:уже )?(?:купил[аи]?|приобрел[аи]?)|(?:купил[аи]?|приобрел[аи]?) я|покупаю)\b"#
            patterns = [Self.purchasePlace]
        } else if Self.matches(#"\b(?:умеет|способен|способна|поддерживает|может делать)\b"#, q) {
            r = .capability; predicate = #"уме|способ|поддерж|позвол|может|выполня"#
        }
        relation = r; valuePatterns = patterns; relationPattern = predicate
    }

    func permits(_ entry: SearchTerms, aliasSubject: Set<String> = []) -> Bool {
        let needed = aliasSubject.isEmpty ? subject : aliasSubject
        if relation == .documentedActivity, let documentedActivity {
            return Self.hasDocumentedActivity(entry.statement, kind: documentedActivity)
        }
        if relation == .completedAction, let invertedCompletionStem,
           Self.hasCarriedCompletion(entry.statement, subject: needed, stem: invertedCompletionStem) { return true }
        if relation == .storage || relation == .objectLocation {
            if Self.hasLiteralPlacement(entry.statement, subject: needed) { return true }
        }
        // Require value and subject in a common assertion span, not separate
        // unrelated sentences. Exact metadata dates belong to the same entry.
        // Newly strict value slots require literal source text. A topic tag
        // or other metadata must never supply a missing property or relation.
        // Physical attributes have no typed metadata value. A topic tag, job
        // stack or course-part title may help retrieve the row, but cannot
        // supply either the object or a dimension/color/mass in its assertion.
        // Leave unparsed subjects and structured event metadata on their
        // existing routes; this only tightens explicit attribute proof.
        let literalAttribute = !needed.isEmpty && [Relation.attribute, .brand, .mass, .volume, .dimension, .temperature].contains { $0 == relation }
        let literalOnly = literalAttribute || relation == .size || relation == .breed || relation == .containedCount || relation == .location || relation == .material || relation == .negativeCause || relation == .servicePrice || relation == .purchasePrice || relation == .clubSupport || relation == .scopedActivity || (relation == .completedAction && invertedCompletion) || requiresFieldContext || requiresPostHoliday
        if literalOnly && needed.isEmpty && !requiresFieldContext && !requiresPostHoliday { return false }
        var text = literalOnly ? entry.statement : entry.raw
        if literalOnly {
            // Contrastive clauses can describe a different item and value.
            text = text.replacingOccurrences(of: #",\s*(?:а|но|зато|однако|тогда как)\s+"#, with: "\n", options: .regularExpression)
        }
        let spans = text.replacingOccurrences(of: #"[.!?;]\s+"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
        return spans.contains { span in
            let words = span.trimmingCharacters(in: .whitespaces)
            if requiresFieldContext && !Self.matches(#"\b(?:в полевых условиях|на местности|в поле)\b"#, span) { return false }
            if requiresPostHoliday && !Self.matches(#"\b(?:после (?:праздника|торжества)|по (?:окончании|завершении) (?:праздника|торжества))\b"#, span) { return false }
            if Self.matches(Self.explicitlyOther, words) {
                if (relation == .completedAction && invertedCompletion) || relation == .purchasePrice || relation == .clubSupport || relation == .count || relation == .containedCount || relation == .breed || relation == .size || relation == .location || relation == .onset || relation == .restrictedCategory || relation == .objectLocation || relation == .income || relation == .databaseUse { return false }
                if let ownerAction, relation != .donor {
                    let actual = Self.first(#"\bя (?:не )?([а-я-]+(?:у|ю|л|ла))\b"#, span).map(RussianInflection.verbKey)
                    if actual != ownerAction { return false }
                }
            }
            guard let relation else { return true }
            let terms = SearchTerms.tokens(span)
            if relation != .count && relation != .servicePrice && relation != .clubSupport && relation != .scopedActivity && !needed.isEmpty && !needed.isSubset(of: literalOnly ? terms : terms.union(entry.topic)) { return false }
            if Self.matches(Self.unknown, span) { return false }
            if relation == .breed || relation == .size || relation == .location || relation == .containedCount {
                if Self.matches(#"\b(?:если|хочу|планиру\w*|собираюсь|подбира\w*|выбира\w*|примеря\w*|возможно|наверное|может быть|не (?:купил[аи]?|приобрел[аи]?|выбрал[аи]?|определил[аи]?))\b"#, span) { return false }
            }
            if relation == .databaseUse {
                if Self.matches(#"\b(?:не (?:использу\w*|применя\w*)|если|возможно|планиру\w*|собираюсь|но)\b|,\s*а\s+"#, span) { return false }
            }
            if relation == .restrictedCategory && Self.matches(#"\bне (?:нрав\w*|люблю|предпочитаю|выращиваю|готовлю|ем|покупаю|собираю)\b"#, span) { return false }
            if relation == .completedAction || relation == .currentUse {
                // A mere intention or hypothetical is not proof of actual
                // action. For explicit completion questions a factual negative
                // ("я еще не ...") may answer the yes/no question.
                if Self.matches(#"\b(?:если|хочу|планиру\w*|попробую|собираюсь|намерен\w*|мог\w* бы|возможно|наверное)\b"#, span) { return false }
                if relation == .currentUse && Self.matches(#"\bне (?:использую|применяю|пользуюсь|играю|работаю)\b"#, span) { return false }
            }
            if relation == .eventLocation || relation == .objectLocation {
                // Refuse negated and hypothetical places, even when they
                // contain an otherwise valid location noun.
                if Self.matches(#"\b(?:если|возможно|наверное|может быть|не (?:в|во|на|у|под|возле|хран\w*|держ\w*|леж\w*|стои\w*|стоят|наход\w*|располож\w*|будет|состоится|проходит))\b"#, span) { return false }
            }
            if relation == .eventLocation {
                // Refuse ambiguous subordinate events and hypothetical venues.
                let events = (try? NSRegularExpression(pattern: Self.event))?.numberOfMatches(
                    in: span, range: NSRange(span.startIndex..., in: span)) ?? 0
                if events != 1 || Self.matches(#"\b(?:если|возможно|наверное|может быть|не (?:будет|состоится|проходит)|после|перед|вместо)\b"#, span) { return false }
            }
            if relation == .donor && !SearchTerms.Requirements.hasNamedDonor(words) { return false }
            if relation == .provenance {
                if Self.matches(#"\b(?:если|возможно|наверное|планиру\w*|собираюсь|не (?:получил[аи]?|купил[аи]?|достал[аи]?ся))\b"#, span) { return false }
                let person = #"(?!(?:кого|кого-то|кого-нибудь|неизвест\w*|него|нее|них|тебя|меня|этого|этой)\b)[а-яa-z][а-яa-z-]+\b"#
                let receipt = #"\b(?:мне достал(?:ся|ась|ось|ись)|достал(?:ся|ась|ось|ись) мне|я (?:получил[аи]?|унаследовал[аи]?))\b[^.!?;]{0,80}\bот\s+"# + person
                let purchase = #"\b(?:я купил[аи]?|купил[аи]? я)\b[^.!?;]{0,80}\bу\s+"# + person
                if !SearchTerms.Requirements.hasNamedDonor(words) &&
                    !Self.matches(receipt, span) && !Self.matches(purchase, span) { return false }
            }
            if relation == .ownerTransaction {
                // Refuse a negated transaction and require the relation and
                // requested object in the same factual span.
                if Self.matches(#"\bне (?:продаю|продал[аи]?|покупаю|купил[аи]?|приобрел[аи]?)\b"#, span) { return false }
                if !needed.isSubset(of: terms) { return false }
            }
            if let relationPattern, !Self.matches(relationPattern, span) { return false }
            if relation == .scopedActivity, let scopedActivity { return Self.matchesScopedSubject(span, subject: needed, kind: scopedActivity.kind) && Self.hasScopedActivity(span, kind: scopedActivity.kind) }
            if relation == .material { return Self.hasMaterial(span, subject: needed, actor: materialActorSubject) }
            if relation == .servicePrice, let servicePredicate {
                return Self.hasServiceQuote(span, subject: needed, service: servicePredicate)
            }
            if relation == .purchasePrice { return Self.hasActualPurchasePrice(span, subject: needed) }
            if relation == .clubSupport, let sportRoot { return Self.hasClubSupport(span, sport: sportRoot) }
            if relation == .negativeCause, let negativeCauseVerb {
                return Self.hasNegativeCause(span, verb: negativeCauseVerb, subject: needed)
            }
            if valuePatterns.isEmpty { return true }
            let evidence = (relation == .eventTime || relation == .duration) ? span + " " + entry.evidence.dropFirst(entry.raw.count) : span
            return valuePatterns.contains { Self.matches($0, evidence) }
        }
    }
}
