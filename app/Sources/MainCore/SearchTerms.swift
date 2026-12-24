import Foundation
import MainDomain
import NaturalLanguage

// Extract only fields which already participate in evidence selection. Sources and
// device labels are never copied to the vectorizer.
struct SearchTerms: Sendable {
    let words, topic, metadata: Set<String>
    let raw, evidence: String
    var all: Set<String> { words.union(topic).union(metadata) }

    static func content(_ d: Draft) -> String {
        [d.text, d.topic, d.vacancy?.stack ?? "", d.vacancy?.stage.rawValue ?? "",
         d.course?.parts.map(\.title).joined(separator: " ") ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    init(_ d: Draft) {
        raw = Self.content(d).normalized
        let date = d.due ?? d.booking?.start ?? d.course?.deadline ?? d.vacancy?.deadline
        let minutes = d.booking.map { " \($0.minutes) минут" } ?? ""
        evidence = raw + (date.map { " " + $0.ISO8601Format() } ?? "") + minutes
        words = Self.tokens(d.text)
        topic = Self.tokens(d.topic)
        metadata = Self.tokens([d.kind.rawValue, d.category.rawValue, d.vacancy?.stack ?? "",
                                d.vacancy?.stage.rawValue ?? "", d.course?.parts.map(\.title).joined(separator: " ") ?? ""]
            .joined(separator: " ")).subtracting(["факт", "общее"])
    }

    static let ignored = Set("""
    какой который сколько где куда откуда кто что как когда почему зачем сейчас теперь этот такой при свой уже
    нужен нужно надо могу мочь мой твой его это сам быть для тебя меня мне про для обычно часто всегда больше всего
    весь очень еще сегодня завтра ли или между наш нам моя я мы ты она они тот вот тут самый после
    найти отыскать напомнить напомни рассказать расскажи требовать проходить известный известно сказать знать правда просто
    один время какой-то каждый именно тогда чем только например также свое него себя нас есть потом затем туда оно их ответить ответь пожалуйста
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    // Small groups for recurrent domain vocabulary. Arbitrary names and the
    // distinction between a project and an event about that project are retained.
    private static let groups: [String: String] = {
        let clusters = [
            "встреча созвон совещание планерка стендап", "курс предмет дисциплина",
            "собеседование интервью", "вакансия стажировка", "дедлайн срок",
            "тренировка борьба", "учеба университет вуз университетский", "экзамен сессия",
            "кружок кружка", "расписание планирование график", "задача дела",
            "предпочитать предпочтение удобно удобнее удобный нравиться любимый любить",
            "телефон смартфон мобильник", "ноутбук ноут лэптоп", "велосипед велик байк",
            "хранить держать лежать храниться", "звать звали зовут звал имя кличка прозвище прозвать называть называться назвать",
            "кинотеатр кинозал", "мультфильм мультик", "настольный настолка", "хоррор ужасы ужас",
            "папа отец", "мама мать", "учитель преподаватель наставник", "собака пес такса",
            "фотоаппарат камера", "источник родник", "заснуть уснуть", "звук шум", "растение цветок",
            "запасной дубликат", "мыльный мыло", "привкус вкус", "пугать бояться страх страшно",
            "плацкарт плацкартный", "торт медовик", "сауна баня погреться", "играть инструмент",
            "поезд вагон", "полка верхний нижний наверху внизу", "пить напиток заказывать заказываю", "читать чтение", "ребенок детство маленький вырасти выросла вырос", "школа школьный",
            "расти выращивать", "собирать коллекционировать коллекция",
            "плавать плавание", "записать записывать заметка", "операционная ос",
            "жил жить проживать", "работа работать", "утро утром", "вечер вечером", "шерсть шерстяной",
            "дом дома домашний", "дача дачный", "кухня кухонный", "окно подоконник",
            "рождение родиться", "обувь туфля туфли", "аллергия аллергический", "подарить дарить",
            "оплата оплатить оплачивать", "ехать ездить добираться", "дорога путь", "учить изучать заниматься"
        ]
        var dict: [String: String] = [:]
        for group in clusters {
            let forms = group.components(separatedBy: " ")
            for word in forms { dict[word] = forms[0] }
        }
        return dict
    }()

    static func tokens(_ text: String) -> Set<String> {
        guard !text.isEmpty else { return [] }
        // NLTagger sometimes keeps sentence-final punctuation with an unknown name.
        let source = text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        guard !source.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = source
        tagger.setLanguage(.russian, range: source.startIndex..<source.endIndex)
        var terms: Set<String> = []
        tagger.enumerateTags(in: source.startIndex..<source.endIndex, unit: .word, scheme: .lemma,
                             options: [.omitPunctuation, .omitWhitespace, .omitOther]) { tag, range in
            let word = String(source[range]).normalized
            let lemma = tag?.rawValue.normalized ?? word
            if !ignored.contains(word), !ignored.contains(lemma),
               word.count >= 3 || word == "ос" || word.first?.isNumber == true || word.first?.isASCII == true && word.count > 1 {
                terms.insert(groups[word] ?? groups[lemma] ?? lemma)
            }
            return true
        }
        return terms
    }

    // Reject a familiar object when the requested property has no supporting
    // evidence. Semantic proximity alone is especially misleading here.
    struct Requirements {
        private let checks: [NSRegularExpression]
        private let required: Set<String>
        private static let facets: [(NSRegularExpression, NSRegularExpression)] = [
            (#"\bкак меня зовут|мое имя\b"#, #"меня зовут|мое имя|зовут меня"#),
            (#"^кем я работаю|по профессии"#, #"работаю|професси|должност"#),
            (#"\bпосле (?:чего|какого)"#, #"после"#),
            (#"\b(?:какого числа|когда|какого месяца).*рожд"#, #"\d|январ|феврал|март|апрел|мая|июн|июл|август|сентябр|октябр|ноябр|декабр"#),
            (#"\bцвет(?:а|ом)?\b|расцветк|окраск"#, #"цвет|окрас|красн|черн|бел[аыо]|зелен|голуб|оранж|желт|фиолет|розов|сер[аыо]|син[ияе]|коричнев|бежев"#),
            (#"\bразмер(?:а|у|ом|ы)?\b|каков[аы]? (?:длина|ширина|габариты)"#, #"размер|длин|ширин|габарит|\d|\b[xslm]{1,4}\b|маленьк|больш|средн|огром"#),
            (#"\bвесит|какой вес|какова масса"#, #"\d|вес|масс|тяжел|легк"#),
            (#"\b(?:материал\w* .*сделан|из чего (?:сделан|изготовлен)|из как\w* материала)"#, #"материал|сделан|изготов|дерев|металл|бумаж|пластик|сталь|стальн|стекл|желез|хлоп|алюмин|кож|камн|ткан|фарфор|шерст"#),
            (#"\b(?:во сколько|в котором часу|в какое время)\b(?!.*(?:обош|обойд|стоит|оцен))"#, #"\d|час|утр|вечер|ночь|ночью|полдень|полночь|обед|рассвет|перед|после|днем|восемь|семь|десять"#),
            (#"\b(?:с какого|в каком|какого) год[ау]|год (?:основания|создания|покупки|начала|выпуска)"#, #"\b(?:1[0-9]|20)\d\d\b|год[ау]?\b"#),
            (#"сколько (?:\w+ )?пар\b"#, #"\bпар(?:ы|а|у|е)?\b"#),
            (#"(?<!во )\b(сколько|количество|численность)\b(?!.*(?:стоит|цен|запла|обош|весит|время|времени|час|начина))"#, #"\d|\b(?:один|одна|два|две|три|четыре|пять|шесть|семь|восемь|девять|десять|несколько|сотн\w*|тысяч\w*|много|пара)\b"#),
            (#"сколько лет|какого возраста|какой возраст"#, #"\d+\s*(год|лет)|возраст"#),
            (#"сколько (?:стоит|заплатил|отдал|стоила?|денег|плачу|потратил)|\bцен[аеу]\b|стоимост|почем\b|обошл|во сколько обход|сколько.*(?:стои[тл]|рублей|плачу|потрат)"#, #"цена|стоим|стоит|руб|евро|доллар|₽|€|\$|бесплат|заплат|тысяч"#),
            (#"\b(?:фирм[аы]|марк[аиу]|бренд\w*|модел[иь])\b|производител"#, #"фирм|марк[аиу]|бренд|модел|производ|[a-z]+\s*\d+"#),
            (#"номер телефона|телефонный номер|по какому номеру|как позвонить"#, #"(?:\+?\d[\s()-]*){6,}"#),
            (#"какой номер|под каким номером|номер телефона|каким номером|серийный номер"#, #"\d|номер"#),
            (#"како\w* (?:объем|вместимость|емкость)|сколько литров"#, #"объем|вмести|емкост|литр|\d+\s*(?:л|мл|гб|gb|тб|tb)\b"#),
            (#"электронн\w* почт|адрес почты|какой (?:email|e-mail)"#, #"@"#),
            (#"уровень"#, #"уров|начина|продвинут|средн|[abc][12]"#),
            (#"кто (?:мне )?подарил|от кого подарок"#, #"дарил|подар|вручил"#),
            (#"сколько (?:метров|километров|минут|часов|штук|раз)\b"#, #"\d|один|два|две|три|четыре|пять|час|метр|пара"#),
            (#"где .*родил|в каком городе .*родил"#, #"родил|родн.*город|место рождения"#),
            (#"\b(?:пароль|пин-код|индекс|почтовый код)\b"#, #"пароль|пин-код|индекс|почтовый код"#),
            (#"\b(?:сколько времени|как долго|длительност|продолжительност)"#, #"долго|минут|час|секунд|дне[йм]|день|дня|недел|месяц|лет|год|\d+:\d+"#),
            (#"\b(?:какого числа|на какую дату|в какой день|по каким дням)\b"#, #"\d|январ|феврал|март|апрел|мая|июн|июл|август|сентябр|октябр|ноябр|декабр|понедель|вторник|сред[ауые]|четверг|пятниц|суббот|воскресен|выходн|будн|завтра|сегодня|ежеднев|каждый день"#),
            (#"\bв каком месяце\b"#, #"январ|феврал|март|апрел|ма[ейя]|июн|июл|август|сентябр|октябр|ноябр|декабр|месяц|\d+[./-]\d+"#),
            (#"на какой улице|адрес(?! почты)|по какой улице"#, #"улиц|переул|проспект|набережн|шоссе|адрес|ул\."#),
            (#"како\w* (?:вокзал|станци|аэропорт)|с какого вокзала"#, #"вокзал|станци|аэропорт"#),
            (#"кто (?:руководит|возглавляет)|дирижер"#, #"руковод|возглав|дириж|ведет"#),
            (#"десерт|сладост"#, #"десерт|слад|пирог|торт|пирож|морожен|булоч|печень"#)
        ].map { (try! NSRegularExpression(pattern: $0.0), try! NSRegularExpression(pattern: $0.1)) }

        init(_ question: String) {
            let q = question.replacingOccurrences(of: #"\b(?:у меня|у нас|мне|нам|мой|моя|наш|наша) "#,
                                                   with: "", options: .regularExpression)
            // Explicitly named constraints cannot be silently replaced by a
            // different value, even when the rest of the question is a match.
            let constraints = [
                #"\b(?:аллергия|реакция|запрет) на ([а-яa-z]+)"#,
                #"\b(?:в|на|из|с) как(?:ой|ом|ую) (библиотек\w*|магазин\w*|музе\w*|школ\w*|кафе|театр\w*)"#,
                #"\bкакие (\w+) (?:растут|живут|продаются)"#,
                #"\b(?:перв\w*|последн\w*) (посмотр\w*|прочита\w*|куп\w*)\b"#
            ]
            required = Set(constraints.compactMap { Intent.capture($0, q)?.first }.flatMap { SearchTerms.tokens($0) })
            let range = NSRange(q.startIndex..., in: q)
            checks = Self.facets.compactMap { $0.0.firstMatch(in: q, range: range) == nil ? nil : $0.1 }
        }

        func permits(_ entry: SearchTerms) -> Bool {
            let text = entry.evidence
            return (required.isEmpty || required.isSubset(of: entry.all)) && checks.allSatisfy { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        }
    }
}
