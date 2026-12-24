import Foundation
import MainDomain

extension Conversation {
    static func activity(_ line: String, records: [Record], date now: Date, shield: Bool, afterPractice: Bool = false) -> Intent? {
        let q = line.normalized
        func match(_ regex: String) -> [String]? { Intent.capture(regex, line) }
        func field(_ name: String) -> String? {
            guard let found = match(#"(?:^|[,;.\n]\s*|\s)(?:"# + name + #")\s*[:—-]?\s+([^,;.\n]+)"#) else { return nil }
            return clean(found[0])
        }
        func candidate(_ draft: Draft, _ row: Record? = nil) -> Intent {
            Self.candidate(draft, existing: row, privateMode: shield, records: records, now: now)
        }
        func courseName(_ input: String) -> String {
            let names = ["физике": "Физика", "математике": "Математика", "статистике": "Статистика",
                         "экономике": "Экономика", "истории": "История", "информатике": "Информатика",
                         "программированию": "Программирование", "алгебре": "Алгебра", "геометрии": "Геометрия"]
            return names[input.normalized] ?? input
        }
        func select(_ kind: Kind, _ phrase: String) -> Record? {
            let name = clean(phrase).normalized
            let alias = kind == .course ? courseName(name).normalized : name
            let rows = records.filter { $0.current?.kind == kind }
            let exact = rows.filter { row in
                guard let title = row.current?.text else { return false }
                return Intent.reference(row) == name || (kind == .course ? courseName(title) : title).normalized == alias
            }
            if exact.count == 1 { return exact.first }
            let near = rows.filter { $0.current.map { name.count >= 3 && $0.text.normalized.contains(name) } == true }
            return near.count == 1 ? near.first : nil
        }
        let missing = "Уточните название или короткий номер записи из раздела памяти."
        let last = records.filter { $0.current?.training != nil }.max { ($0.current?.observed ?? .distantPast) < ($1.current?.observed ?? .distantPast) }
        if let c = match(#"^(?:выдели|заложи|давай выделим|хочу выделить) (\d{1,3}) мин\w* на (?:подготовку (?:по|к) |цель )?(.+)$"#),
           let minutes = Int(c[0]) {
            let name = c[1].normalized
            let isSport = ["борьбу", "тренировку", "борьбу завтра", "следующую тренировку"].contains(name)
            let matches = isSport ? [last].compactMap { $0 } :
                [Kind.course, .job, .goal].compactMap { select($0, name) }
            guard matches.count == 1, let row = matches.first else { return .reply(missing) }
            guard var draft = try? Modules.preparation(row, minutes: minutes, records: records) else {
                return .reply("Уточните длительность и проверьте, актуальна ли запись.")
            }
            if name == "борьбу завтра" {
                draft.booking?.earliest = Schedule.day(now, plus: 1)
                draft.due = Intent.due("завтра", now: now)
            }
            return candidate(draft)
        }
        if q != "что по борьбе", let c = match(#"^(?:какая (?:у меня )?(?:оценка|итоговая оценка)|какой балл|что (?:у меня )?(?!по вакансии)|покажи (?:оценки|успеваемость)|как подготовиться|как дела|посчитай (?:оценку|балл))\s*по (.+)$"#) {
            guard let row = select(.course, c[0]), let course = row.current else { return .reply(missing) }
            return .reply(course.text + " " + Intent.reference(row) + "\n" + Modules.detail(course))
        }
        if let c = match(#"^(?:исправь (?:оценку |балл )?|у меня )?по (.+?) за (.+?) (?:получил[а]? |теперь |на )?(\d+(?:[,.]\d+)?)$"#),
           let row = select(.course, c[0]), var d = row.current,
           let i = d.course?.parts.firstIndex(where: { $0.title.normalized == c[1].normalized }) {
            d.course?.parts[i].score = c[2]
            return candidate(d, row)
        }
        if let c = match(#"^(?:у меня |предмет |курс |по )?([^,:;\n]{1,90})[:,;]\s*(.+)$"#),
           q.hasPrefix("по ") || q.hasPrefix("курс ") || q.hasPrefix("предмет ") || q.contains("вес ") && q.contains("%") {
            let title = courseName(clean(c[0]))
            let existing = select(.course, title)
            if existing == nil && title.hasPrefix("#") { return .reply(missing) }
            var d = existing?.current ?? Draft.entry(.course, title: title)
            var course = d.course ?? Course()
            var parts: [GradePart] = []
            let fields = c[1].components(separatedBy: try! NSRegularExpression(pattern: #"(?<!\d),|,(?!\d)|[;\n]"#))
            for raw in fields {
                let piece = clean(raw), value = piece.normalized
                guard !value.isEmpty else { continue }
                if let x = Intent.capture(#"^(?:порог|проходной балл)\s*[:=]?\s*(\d+(?:[,.]\d+)?|\?)$"#, piece) {
                    course.threshold = x[0] == "?" ? "" : x[0]
                } else if let x = Intent.capture(#"^шкала\s*(5|10|100)$"#, piece) {
                    course.scale = Int(x[0]) ?? 10
                } else if value.contains("округл") {
                    if value.contains("вниз") { course.rounding = .down }
                    else if value.contains("сот") { course.rounding = .hundredths }
                    else if value.contains("десят") { course.rounding = .tenths }
                    else if value.contains("цел") { course.rounding = .whole }
                    else { return .reply("Как округлять итог — до целого, десятых, сотых или вниз до целого?") }
                } else if let x = Intent.capture(#"^(?:дедлайн|срок|сдать до)\s*[:]?\s*(.+)$"#, piece) {
                    guard let end = Intent.due(x[0], now: now) else { return .reply("Уточните дату дедлайна.") }
                    course.deadline = end
                } else if let x = Intent.capture(#"^(.+?)\s*[:—-]?\s+(\d+(?:[,.]\d+)?|\?)(?:\s*(?:вес|×|с весом|\()?\s*(\d+(?:[,.]\d+)?|\?)\s*%\)?)?$"#, piece) {
                    parts.append(GradePart(clean(x[0]), x[1] == "?" ? "" : x[1], x[2] == "?" ? "" : x[2]))
                } else { return .reply("Неясен компонент «\(piece)». Пример ввода — «контрольная 7 вес 40%». Для неизвестного балла укажите ?.") }
            }
            guard Set(parts.map { $0.title.normalized }).count == parts.count else {
                return .reply("Есть разные оценки одного компонента. Укажите его один раз.")
            }
            for part in parts {
                if let i = course.parts.firstIndex(where: { $0.title.normalized == part.title.normalized }) {
                    course.parts[i].score = part.score
                    if !part.percent.isEmpty { course.parts[i].percent = part.percent }
                } else { course.parts.append(part) }
            }
            d.course = course
            return candidate(d, existing)
        }
        if q.contains("отправ") && (q.contains("отклик") || q.contains("письмо") || q.contains("резюме")) {
            return .reply("Внешняя отправка не подключена. Могу подготовить черновик по названию вакансии.")
        }
        if let c = match(#"^(?:наш[её]л|нашла|присмотрел|добавь|есть|сохрани) (?:ваканси[юя]|стажировк[уа])\s*[: ]\s*([^,;\n]+)"#) {
            let title = clean(c[0])
            var d = Draft.entry(.job, title: title)
            var job = Vacancy()
            if q.contains("стажиров") { job.level = "Стажировка" }
            job.level = field("уровень") ?? job.level
            job.stack = match(#"(?:стек|технологии)[ :]+(.+?)(?:[,;]\s*(?:формат|уровень|ссылка|удал[её]нно|гибрид|офис|приоритет|дедлайн|проверил)|$)"#)?.first.map(clean) ?? ""
            if q.contains("удален") { job.format = .remote }
            if q.contains("гибрид") { job.format = .hybrid }
            if q.contains("офис") { job.format = .office }
            if q.contains("приоритет высокий") { job.priority = .high }
            if q.contains("проверил сегодня") { job.checked = now }
            if let url = match(#"(https?://[^\s,;]+)"#)?.first { job.url = url }
            if let term = match(#"(?:дедлайн|срок)[ :]+([^,;\n]+)"#)?.first.map(clean) {
                guard let deadline = Intent.due(term, now: now) else { return .reply("Когда заканчивается приём откликов?") }
                job.deadline = deadline
            }
            d.vacancy = job
            return candidate(d)
        }
        if let c = match(#"^(?:меня )?(пригласили на (?:интервью|собеседование)|получил оффер|я откликнулся|я откликнулась|закрой вакансию|готовлюсь к интервью)(?: по вакансии| по| на| в)? (.+)$"#) {
            guard let row = select(.job, c[1]), var d = row.current else { return .reply(missing) }
            let status = c[0].normalized
            d.vacancy?.stage = status.contains("оффер") ? .offer : status.contains("откликнул") ? .applied :
                status.contains("закрой") ? .closed : status.contains("готовлюсь") ? .preparing : .interview
            return candidate(d, row)
        }
        if let c = match(#"^(?:подготовь|напиши|составь|нужен) (?:черновик|отклик|сопроводительное письмо)(?: отклика)? (?:на|по|для) (?:вакансию |вакансии )?(.+)$"#) {
            guard let row = select(.job, c[0]), var d = row.current else { return .reply(missing) }
            let body = Modules.letter(d, records: records)
            if let old = d.vacancy?.letter, !old.isEmpty { return .reply("Сохранённый черновик · без отправки\n" + old) }
            d.vacancy?.letter = body
            return candidate(d, row)
        }
        if let c = match(#"^(?:насколько (?:я )?подхожу|подхожу ли я) (?:для |в )?(.+?)(?:[?.!, ]+подготовь (?:ответ|отклик|черновик))?$"#) {
            let phrase = clean(c[0])
            let exact = select(.job, phrase)
            let base = phrase.hasSuffix("у") ? String(phrase.dropLast()) : phrase
            guard let job = (exact ?? select(.job, base))?.current else { return .reply(missing) }
            let match = Modules.advice(job, records: records)
            let letter = q.contains("подготовь") ? "\nЧерновик без отправки\n" + Modules.letter(job, records: records) : ""
            return .reply(match + letter)
        }
        if let c = match(#"^(?:как подготовиться к|что по вакансии|покажи вакансию|подхожу ли я для) (?:вакансии |собеседованию в |интервью в )?(.+)$"#),
           let row = select(.job, c[0]), let d = row.current {
            return .reply(Modules.detail(d) + "\n" + Modules.advice(d, records: records))
        }
        if q.contains("ваканси") || q.contains("стажировк") {
            if q.contains("покажи") || q.contains("какие") || q.contains("мои") {
                let format: WorkFormat? = q.contains("удален") ? .remote : q.contains("гибрид") ? .hybrid : q.contains("офис") ? .office : nil
                let stage: Stage? = q.contains("собеседован") || q.contains("интервью") ? .interview :
                    q.contains("оффер") ? .offer : q.contains("закрыт") ? .closed : nil
                let level = field("уровень|уровня") ?? (q.contains("стажиров") ? "стаж" : "")
                let jobs = records.compactMap { row -> String? in
                    guard let d = row.current, let job = d.vacancy,
                          job.matches(stack: field("стек|со стеком") ?? "", level: level,
                                      format: format, stage: stage)
                    else { return nil }
                    return "\(d.text) \(Intent.reference(row)) · \(job.stage.rawValue)\n" + Modules.advice(d, records: records)
                }
                return .reply(jobs.isEmpty ? "В локальном каталоге нет подходящих записей." : jobs.joined(separator: "\n\n"))
            }
        }
        if ["как прошла последняя тренировка", "что отработать на следующей тренировке", "что по борьбе", "покажи последнюю тренировку"].contains(q) {
            guard let row = last, let d = row.current else { return .reply("В дневнике ещё нет тренировок.") }
            return .reply(Intent.reference(row) + "\n" + Modules.detail(d))
        }
        let correcting = q.contains("последней тренировке") || q.hasPrefix("исправь тренировку")
        if afterPractice || correcting || q.contains("вернулся с борьбы") || q.contains("с тренировки") ||
           q.hasPrefix("тренировка ") || q.hasPrefix("на тренировке ") || q.hasPrefix("вчера на тренировке ") ||
           q.hasPrefix("сегодня на тренировке ") || q.hasPrefix("на борьбе") || q.hasPrefix("сегодня на борьбе") || q.hasPrefix("вчера на борьбе") {
            let row = correcting ? last : nil
            if correcting && row == nil { return .reply(missing) }
            var d = row?.current ?? Draft.entry(.workout, title: "Борьба")
            if q.contains("завтра") || q.contains("будет тренировка") {
                return .reply("В дневник входят прошедшие тренировки. Во сколько начинается и заканчивается будущая тренировка?")
            }
            if let date = match(#"(\b\d{4}-\d\d-\d\d\b|\b\d\d\.\d\d\.\d{4}\b)(?: в (\d{1,2}:\d\d))?"#) {
                guard let time = Intent.due(date[0] + " " + (date[1].isEmpty ? "00:00" : date[1]), now: now), time <= now else {
                    return .reply("Проверьте дату прошедшей тренировки.")
                }
                d.observed = time
            } else if row == nil { d.observed = q.contains("вчера") ? now.addingTimeInterval(-86400) : now }
            var w = d.training ?? Training()
            w.minutes = Self.minutes(line) ?? w.minutes
            w.techniques = field("при[её]мы?|отрабатывали|отрабатывал|тренировали|разбирали") ?? w.techniques
            w.positions = field("позици[яи]|из позиции") ?? w.positions
            w.success = field("(?<!не )получилось|(?<!не )получался|(?<!не )удалось|успех") ?? w.success
            w.difficulty = field("сложно было|было сложно|трудно|сложно|трудности|проблема|не получилось|не получался|не удалось") ?? w.difficulty
            w.next = field("в следующий раз|дальше|цель") ?? w.next
            if let n = match(#"нагрузк[аиу]\s*[:—-]?\s*(?:была |на )?(\d+)"#) { w.load = Int(n[0]) }
            if let n = match(#"восстановлени[ея]\s*[:—-]?\s*(?:было |на )?(\d+)"#) { w.recovery = Int(n[0]) }
            if w == Training() { return .reply("Сколько длилась тренировка и что отрабатывали?") }
            d.training = w
            return candidate(d, row)
        }
        return nil
    }
}

private extension String {
    func components(separatedBy regex: NSRegularExpression) -> [String] {
        regex.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: "\n")
            .components(separatedBy: "\n")
    }
}
