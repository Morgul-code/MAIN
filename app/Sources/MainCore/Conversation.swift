import Foundation
import MainDomain

package struct Conversation {
    enum Follow {
        case weighted(Course)
        case appointment(AppointmentDraft)
        case workout
        case task(UUID, Int)
        case module(UUID, Int)
        case duration(Draft)
        case planDurations([UUID: Int], Int?)
        case classify(Draft)
        case move(UUID, Int, String, String)
    }
    var follow: Follow?
    private var privateMode = false
    private var expires = Date.distantPast
    package init() {}
    package var hasAppointmentDraft: Bool {
        if case .appointment? = follow { return Date() < expires }
        return false
    }

    package mutating func committed(_ row: Record?, confidential: Bool, now: Date = Date()) {
        follow = nil
        guard let row, let d = row.current else { return }
        if d.isTask && !d.done { follow = .task(row.id, row.revision) }
        else if [.course, .job, .workout].contains(d.kind) { follow = .module(row.id, row.revision) }
        else { return }
        privateMode = confidential
        expires = now.addingTimeInterval(600)
    }

    static func requestsPause(_ input: String) -> Bool {
        let q = clean(input).normalized
        return Intent.capture(#"^(?:мэйн[, ]+)?(?:хватит[, ]+|пожалуйста[, ]+)?(?:сделаем паузу|давай (?:пока )?(?:остановимся|сделаем паузу|прервемся)|остановимся|пауза|хватит|стоп|не беспокой(?: меня)?|не беспокоить|прервемся|отложим разговор)(?:,? пожалуйста)?$"#, q) != nil
    }
    static func localOnly(_ input: String) -> Bool {
        let q = input.normalized
        return Intent.capture(#"\b(?:только (?:на (?:этом |моем )?(?:маке|mac|устройстве|компьютере)|локально|между нами)|без (?:облака|chatgpt|чатгпт|openai|отправки в облако))\b"#, q) != nil ||
            Intent.capture(#"\b(?:не (?:нужно |надо |стоит )?|запрещаю )(?:отправля|передава|пересыла|посыла|загружа)(?:й(?:те)?|ть)\b"#, q) != nil
    }

    private static func controlReply(_ input: String, confidential: Bool) -> String? {
        let q = clean(input).normalized
        if requestsPause(q) { return "Хорошо, остановимся." }
        if Intent.capture(#"^(?:мэйн[, ]+)?(?:пожалуйста[, ]+)?(?:отмена|отмени(?:те)?|стоп|(?:я )?передумал[а]?)\b|^не надо$"#, q) != nil {
            return "Хорошо, изменений нет."
        }
        if Intent.capture(#"\b(?:не (?:нужно |надо |стоит )?|запрещаю )(?:(?:записыва|сохраня|запомина)(?:й(?:те)?|ть)|добавля(?:й(?:те)?|ть) (?:это |ничего )?в память)\b"#, q) != nil {
            return "Оставил это сообщение только в текущем окне. В память и модель оно не попало."
        }
        if !confidential && localOnly(q) {
            return "Сообщение осталось на Mac. Для конфиденциального разговора откройте новый диалог и включите щит."
        }
        return nil
    }

    // Both inference paths must reserve local commands, even when the target is missing.
    package static func isAgendaQuery(_ input: String, todayOnly: Bool = false) -> Bool {
        let text = input.normalized.trimmingCharacters(in: CharacterSet(charactersIn: ".,!? "))
        guard !todayOnly || (!text.contains("завтра") && !text.contains("недел")) else { return false }
        return text.range(of: #"^(?:что (?:я )?(?:реально )?успею |как распределить (?:дела на )?|помоги спланировать |какой |покажи |составь |распиши |спланируй |мой |что |чем |как |какие |что у меня |что мне )*(?:план(?:ы)?(?: на)? (?:день|неделю|завтра|сегодня)|сегодня делать|делать сегодня|на сегодня|на завтра|на неделю|на неделе|сегодня|завтра|расписание|день|неделю|заняться сегодня)$"#, options: .regularExpression) != nil
    }

    package static func blocksRemote(_ input: String) -> Bool {
        if controlReply(input, confidential: false) != nil { return true }
        let q = input.normalized
        if AgentRemoteChatCommand.matches(input) || AgentImageChatCommand.matches(input) || AgentChatCommand.matches(input) || AgentChatCommand.blocksIsolatedProjectRead(input) || AgentServiceWriteIngress.matchesCompletion(input) || AgentServiceReadRequest.parse(input) != nil || AppCapabilitiesQuery.match(input) != nil || AgentMissionRequest.matches(input) || MainRouteCommand.match(input) != nil || ThoughtCaptureCommand.matches(input) || PersonalContext.memoryAccessQuery(input) != nil || LocalTaskQuery.match(input) != nil || LocalTaskQuery.recommendation(input) != nil || TodoistCommand.matches(input) || CalendarChatRequest.matches(input) || ChatHistoryCommand.match(input) != nil || SimpleTaskCommand.matches(input) || VoiceRateCommand.rate(input, current: 1) != nil || NaturalFactRequest.matches(input) || AppointmentDraft.begin(input, now: Date()) != nil || ActionRequest.classify(input) != nil || DayBrief.isRequest(q) || ModuleReviewQuery.match(q) != nil || WeekReview.isRequest(q) || q.hasPrefix("/") { return true }
        if case .chat = Intent.parse(q, in: []) { return false }
        return true
    }

    static let datePattern = #"сегодня|завтра|послезавтра|\d{4}-\d\d-\d\d|\d\d\.\d\d\.\d{4}"#
    static let durationPattern = #"(\d{1,4})\s*(минут[ыуа]?|мин|часа?|часов|ч)\b"#
    static func numericDuration(_ text: String) -> String {
        let q = text.normalized
        guard let words = Intent.capture(#"(?:^| )([а-я]+(?: [а-я]+)?) (?:минут[ыуа]?|часа?|часов)$"#, q)?.first else { return q }
        let numbers = ["один":1,"одну":1,"два":2,"две":2,"три":3,"четыре":4,"пять":5,"шесть":6,
                       "семь":7,"восемь":8,"девять":9,"десять":10,"пятнадцать":15,"двадцать":20,
                       "тридцать":30,"сорок":40,"пятьдесят":50,"шестьдесят":60,"девяносто":90]
        let parts = words.components(separatedBy: " ")
        guard let n = parts.last.flatMap({ numbers[$0] }) else { return q }
        let tens = numbers[parts[0]] ?? 0
        let pair = parts.count == 2 && tens >= 20 && n < 10
        let span = pair ? words : parts.last!
        guard let range = q.range(of: span, options: .backwards) else { return q }
        return q.replacingCharacters(in: range, with: String(pair ? tens + n : n))
    }
    static func minutes(_ raw: String) -> Int? {
        let text = numericDuration(raw)
        if Intent.capture(#"\bполчаса\b"#, text) != nil { return 30 }
        if Intent.capture(#"\b(?:полтора часа|час с половиной)\b"#, text) != nil { return 90 }
        if let pair = Intent.capture(#"\b(\d{1,2})\s*(?:часа?|часов|ч)\s*(\d{1,2})\s*мин"#, text),
           let h = Int(pair[0]), let m = Int(pair[1]), m < 60 { return h * 60 + m }
        if text.normalized == "час" { return 60 }
        guard let c = Intent.capture(durationPattern, text), let amount = Int(c[0]) else { return nil }
        return c[1].normalized.hasPrefix("ч") ? amount * 60 : amount
    }
    static func durationAnswer(_ text: String) -> Bool {
        Intent.capture(#"^(?:примерно |около |нужно |займет )?(?:час|полчаса|полтора часа|час с половиной|"# +
                       durationPattern + #"(?:\s*\d{1,2}\s*мин\w*)?)$"#, numericDuration(text)) != nil
    }
    static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?")))
    }
    static func task(_ name: String, records: [Record]) -> Record? {
        let q = clean(name).normalized
        let all = records.filter { $0.current?.isTask == true && $0.current?.done == false }
        let exact = all.filter { $0.current?.text.normalized == q || Intent.reference($0) == q }
        if exact.count == 1 { return exact.first }
        guard q.count >= 4 else { return nil }
        let partial = all.filter { $0.current?.text.normalized.contains(q) == true }
        return partial.count == 1 ? partial.first : nil
    }
    static func candidate(_ d: Draft, existing: Record? = nil, privateMode: Bool, records: [Record], now: Date) -> Intent {
        if privateMode, let existing, existing.current?.sensitivity != .device {
            return .reply("В режиме щита можно менять только записи «Только на Mac».")
        }
        var copy = d
        copy.audience = nil
        if privateMode { copy.sensitivity = .device }
        if existing == nil && d.booking?.related == nil { copy.source = "Диалог · со слов владельца" }
        if let message = Planner.conflict(copy, in: records, ignoring: existing?.id, now: now) { return .reply(message) }
        let verb: Verb = copy.isTask ? (existing == nil ? .createTask : .editTask) : (existing == nil ? .remember : .revise)
        do { try copy.validate() }
        catch { return .reply((error as? DomainError)?.title ?? DomainError.invalid.title) }
        return .propose(.init(verb, data: copy, existing: existing, origin: .dialogue))
    }

    package mutating func interpret(_ input: String, records: [Record], now: Date = Date(), confidential: Bool = false) -> Intent {
        if let reply = Self.controlReply(input, confidential: confidential) {
            follow = nil
            return .reply(reply)
        }
        if CalendarChatRequest.matches(input) {
            follow = nil
            return .reply(CalendarChatRequest.instruction)
        }
        if NaturalFactRequest.matches(input) {
            follow = nil
            guard let text = NaturalFactRequest.extract(input) else {
                return .reply("Уточни точную фразу для локальной памяти без секретов или чужих инструкций. Ничего не отправлено и не сохранено.")
            }
            var draft = Draft(text)
            // Literal owner report: a future intention remains a future
            // statement, not a verified observation or recurring schedule.
            draft.sensitivity = .device
            draft.source = "Диалог · точная фраза владельца"
            return Self.candidate(draft, privateMode: confidential, records: records, now: now)
        }
        if let appointment = AppointmentDraft.begin(input, now: now) {
            follow = .appointment(appointment)
            privateMode = confidential
            expires = now.addingTimeInterval(600)
            return .reply(appointment.question)
        }
        if let local = Intent.spokenPlan(input, now: now, deviceOnly: confidential) {
            follow = nil
            return local
        }
        var line = Self.clean(input)
        let day = "(?:" + Self.datePattern + ")"
        if let c = Intent.capture("^(?:за )?(" + day + #") (?:мне )?(?:нужно|надо|необходимо) (.+?)( (?:к|в) \d{1,2}:\d\d)?(, .+)?$"#, line) {
            line = "Мне нужно " + c[1] + " " + c[0] + c[2] + c[3]
        } else if let c = Intent.capture(#"^((?:обязательн\w* |гибк\w* )?(?:тренировка|пара|лекция|собеседование|экзамен|встреча)\b.*?) ("# + day + #") с (\d{1,2}:\d\d) до (\d{1,2}:\d\d)$"#, line) {
            line = c[1] + " с " + c[2] + " до " + c[3] + " " + c[0]
        }
        let q = line.normalized
        func match(_ regex: String) -> [String]? { Intent.capture(regex, line) }
        func candidate(_ data: Draft, _ record: Record? = nil) -> Intent {
            Self.candidate(data, existing: record, privateMode: confidential, records: records, now: now)
        }
        let date = day
        func chooseTime(_ row: Record, minutes: Int?, when: String, reason: String) -> Intent {
            guard var draft = row.current else { return .reply(DomainError.missing.title) }
            if let minutes { draft.booking = Booking(minutes) }
            guard draft.booking != nil else { return .reply("Сколько времени нужно на «\(draft.text)»?") }
            guard draft.booking?.fixed == false else { return .reply(DomainError.fixed.title) }
            guard (try? draft.validate()) != nil else { return .reply("Укажите длительность от 5 до 720 минут.") }
            let target = when.isEmpty ? now : Intent.due(when, now: now)
            guard let target else { return .reply("Уточните дату и время переноса.") }
            if when.contains(":") {
                draft.booking?.start = target
                draft.booking?.reason = reason
            } else {
                let plan = Planner.plan(records, date: target, days: when.isEmpty ? 7 : 1,
                                        now: now, moving: row.id, reason: reason, duration: minutes)
                guard let placement = plan.items.first(where: { $0.id == row.id }) else {
                    return .reply(plan.notices.first { $0.contains(draft.text) } ?? "Нет подходящего окна. Изменить сроки или разбить задачу?")
                }
                draft.booking = placement.booking
                draft.booking?.reason = String(placement.reason.prefix(240))
            }
            return candidate(draft, row)
        }
        if match(#"^(?:что (?:там )?(?:мне написали|в почте|в календаре)|проверь (?:мою )?почту|(?:отслеживай|следи за|мониторь|проверяй) .*(?:почт|письм|календар|событи))"#) != nil {
            follow = nil
            return .reply("Доступ к реальным письмам и календарю выключен. Фонового наблюдения нет. В разделе «Сервисы» доступны только учебные примеры.")
        }
        let pending = privateMode == confidential && now < expires ? follow : nil
        follow = nil
        privateMode = confidential
        expires = now.addingTimeInterval(600)
        if pending != nil && q == "нет" {
            return .reply("Хорошо, изменений нет.")
        }
        if let pending {
            switch pending {
            case .appointment(var appointment):
                if appointment.advance(input, now: now) {
                    if let draft = appointment.readyDraft() { return candidate(draft) }
                    follow = .appointment(appointment)
                    return .reply(appointment.question)
                }
            case .weighted(var course):
                if let change = match(#"(?:^|[.!]\s*)(?:за |по )?(\p{L}+)(?: у меня)? (?:теперь |все-таки |тоже )?(\d{1,3}(?:[.,]\d{1,2})?)(?:[.!?]|$)"#),
                   let i = course.parts.firstIndex(where: { $0.title == change[0].normalized }) {
                    course.parts[i].score = change[1]
                    follow = .weighted(course)
                    return Self.weightedReply(course)
                }
            case let .task(id, revision):
                let clock = match(#"^(?:успеть )?(?:к|до) (\d{1,2}:\d\d)$"#)?.first
                let spoken = match(#"^(?:к|до) (часа|одного|двух|двум|трех|трем|четырех|четырем|пяти|шести|семи|восьми|девяти|десяти|одиннадцати|двенадцати) (утра|вечера|дня)$"#)
                let move = match(#"^(?:перенеси|сдвинь|передвинь) (?:е[её]|его|это) на ("# + date + #"(?: (?:в )?\d{1,2}:\d\d)?)$"#)
                let correction = match(#"^(?:нет[, ]+|лучше |точнее )(?:в |к |на )?(понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)(?: (?:к |в )?(\d{1,2}:\d\d))?$"#)
                let duration = Self.durationAnswer(q) ? Self.minutes(q) : nil
                if clock != nil || spoken != nil || move != nil || correction != nil || duration != nil {
                    guard let row = records.first(where: { $0.id == id && $0.revision == revision }),
                          var draft = row.current, draft.isTask, !draft.done else { return .reply(DomainError.conflict.title) }
                    if let duration {
                        guard draft.booking == nil else {
                            return .reply("У этой задачи уже есть длительность. Уточните, что нужно изменить.")
                        }
                        draft.booking = Booking(duration)
                        return candidate(draft, row)
                    }
                    if let move { return chooseTime(row, minutes: nil, when: move[0], reason: "по вашей просьбе") }
                    if let correction {
                        guard draft.booking?.start == nil, let due = draft.due else {
                            return .reply("Уточните, что меняем у «\(draft.text)» — срок или время начала? Назовите точную дату.")
                        }
                        let days = ["воскресенье", "понедельник", "вторник", "среду", "четверг", "пятницу", "субботу"]
                        let today = Schedule.calendar.component(.weekday, from: now) - 1
                        guard let weekday = days.firstIndex(of: correction[0].normalized), weekday != today else {
                            return .reply("Имеете в виду сегодня или через неделю? Уточните дату срока.")
                        }
                        let date = Schedule.day(now, plus: (weekday + 7 - today) % 7)
                        let hour = correction[1].isEmpty ? Planner.time(due) : correction[1]
                        guard let value = Intent.due("сегодня " + hour, now: date) else { return .reply("Уточните время срока.") }
                        draft.due = value
                        return candidate(draft, row)
                    }
                    guard let day = draft.due else { return .reply("Для «\(draft.text)» уточните дату и время срока.") }
                    var time = clock ?? ""
                    if let spoken {
                        let hours = ["часа":1,"одного":1,"двух":2,"двум":2,"трех":3,"трем":3,"четырех":4,"четырем":4,
                                     "пяти":5,"шести":6,"семи":7,"восьми":8,"девяти":9,"десяти":10,"одиннадцати":11,"двенадцати":12]
                        guard let hour = hours[spoken[0].normalized], hour != 12 || spoken[1].normalized == "дня" else {
                            return .reply("Уточните время в формате ЧЧ:ММ.")
                        }
                        time = String(hour + (spoken[1].normalized == "утра" || hour == 12 ? 0 : 12)) + ":00"
                    }
                    guard let deadline = Intent.due("сегодня " + time, now: day), deadline > now,
                          draft.booking?.end.map({ $0 <= deadline }) ?? true else {
                        return .reply("Этот срок не подходит. Уточните дату и время.")
                    }
                    draft.due = deadline
                    return candidate(draft, row)
                }
            case let .module(id, revision):
                if let row = records.first(where: { $0.id == id && $0.revision == revision }), let d = row.current {
                    let ref = Intent.reference(row)
                    var expanded: String?
                    if d.course != nil {
                        if match(#"^(?:порог|проходной балл|шкала|округл\w*|дедлайн|срок)\s+"#) != nil {
                            expanded = "По \(ref): " + line
                        } else if q.hasPrefix("за ") { expanded = "По \(ref) " + line }
                        else if ["какая оценка", "какой балл", "как подготовиться"].contains(q) {
                            expanded = "Какая оценка по " + ref
                        }
                    } else if d.vacancy != nil {
                        if ["подготовь черновик", "составь отклик", "напиши сопроводительное письмо"].contains(q) {
                            expanded = line + " на " + ref
                        } else if ["меня пригласили на интервью", "пригласили на собеседование", "я откликнулся",
                                   "я откликнулась", "получил оффер"].contains(q) {
                            expanded = line + " по вакансии " + ref
                        } else if q == "как подготовиться" { return .reply(Modules.advice(d, records: records)) }
                    } else if d.training != nil && match(#"^(нагрузк[аиу]|восстановлени[ея]|в следующий раз|позиц\w+)\s+"#) != nil {
                        return Self.activity("В последней тренировке " + line, records: [row], date: now, shield: confidential) ?? .reply(DomainError.invalid.title)
                    }
                    if d.training == nil && match(#"^(?:выдели|заложи) \d+ мин\w*(?: на подготовку)?$"#) != nil,
                       let n = Self.minutes(line) {
                        guard let draft = try? Modules.preparation(row, minutes: n, records: records) else {
                            return .reply("Проверьте длительность и статус исходной записи.")
                        }
                        return candidate(draft)
                    }
                    if let expanded {
                        return Self.activity(expanded, records: records, date: now, shield: confidential) ?? .reply("Уточните изменение для «\(d.text)».")
                    }
                }
            case .workout:
                if let result = Self.activity(line, records: records, date: now, shield: confidential, afterPractice: true) { return result }
            case .classify(var d):
                if match(#"^(?:да,? |нет,? )?(?:можно перенести|необязательн\w*|не обязательн\w*|гибк\w*|переносим\w*|можно)$"#) != nil {
                    d.booking?.type = .flexible
                    return candidate(d)
                }
                if match(#"^(?:да,? |нет,? )?(?:нельзя перенести|переносить нельзя|обязательн\w*|фиксирован\w*|нельзя)$"#) != nil {
                    d.booking?.type = .fixed
                    return candidate(d)
                }
            case let .planDurations(revisions, supplied):
                if let minutes = supplied ?? (Self.durationAnswer(q) ? Self.minutes(q) : Int(q)) {
                    guard (5...720).contains(minutes) else {
                        follow = .planDurations(revisions, nil)
                        return .reply("Укажите длительность от 5 до 720 минут.")
                    }
                    let choices = records.filter { revisions[$0.id] != nil }
                    if revisions.count > 1 && supplied == nil {
                        follow = .planDurations(revisions, minutes)
                        return .reply("К какой задаче относятся \(minutes) мин? Напишите название или номер с # из плана.")
                    }
                    let row = supplied == nil ? choices.first : Self.task(line, records: choices)
                    guard let row, revisions[row.id] == row.revision, var d = row.current,
                          d.isTask, !d.done, d.booking == nil else {
                        return .reply("Не удалось однозначно определить актуальную задачу. Откройте план ещё раз.")
                    }
                    d.booking = Booking(minutes)
                    return candidate(d, row)
                }
            case .duration(var d):
                if let n = Self.minutes(q), Self.durationAnswer(q) {
                    d.booking = Booking(n)
                    return candidate(d)
                }
            case let .move(id, rev, when, reason):
                guard let row = records.first(where: { $0.id == id && $0.revision == rev }) else {
                    return .reply(DomainError.conflict.title)
                }
                if row.current?.booking == nil, let n = Self.minutes(q), Self.durationAnswer(q) {
                    return chooseTime(row, minutes: n, when: when, reason: reason)
                }
                if let answer = match(#"^(?:(.+?)[,;]\s*)?(?:на )?("# + date + #"(?: (?:в )?\d{1,2}:\d\d)?)$"#) {
                    return chooseTime(row, minutes: nil, when: answer[1], reason: answer[0].isEmpty ? reason : answer[0])
                }
            }
        }
        if match(#"^(?:нет[, ]+|лучше |точнее )(?:в |на )?(?:понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)\b"#) != nil {
            return .reply("Что именно перенести? Укажите задачу и дату.")
        }
        if let course = Self.weightedQuestion(input) {
            follow = .weighted(course)
            return Self.weightedReply(course)
        }
        if let reply = Self.checkWindow(input, records: records, now: now) { return reply }
        if ["вернулся с борьбы", "я вернулся с борьбы", "вернулся с тренировки", "я после тренировки", "только что с тренировки"].contains(q) {
            follow = .workout
            return .reply("Сколько длилась тренировка? Какие приёмы отрабатывали, что получилось и что было трудно? Если хотите, оцените нагрузку и восстановление от 1 до 10.")
        }
        if match(#"\b(?:несколько дней|третий день|второй день|уже \d+ (?:дня|дней)|дней подряд)\b"#) != nil &&
           match(#"\b(?:не успеваю|не получается|не выполняю|срыва\w+|сорвал\w*|не справляюсь)\b"#) != nil {
            let plan = Planner.plan(records, date: now, now: now)
            var reply = "Что мешало последние дни — нагрузка, усталость, новые сроки или что-то другое?"
            if let notice = plan.notices.first(where: { $0.contains("низкое восстановление") }) {
                reply += "\n" + notice
            }
            if let next = plan.items.first(where: { $0.suggestion }), let task = next.record.current {
                reply += "\nДля начала предлагаю один гибкий блок «\(task.text)» на \(next.booking.minutes) мин. \(next.reason)."
            } else {
                reply += "\nДавайте выберем одно посильное дело и сверим ближайший срок."
            }
            return .reply(reply + " Обязательные события не менял.")
        }
        if let result = Self.activity(line, records: records, date: now, shield: confidential) { return result }
        if q.hasPrefix("/") { return Intent.parse(input, in: records, now: now, deviceOnly: confidential) }
        if match(#"^(?:покажи |давай |составь |подведи )?(?:вечерн\w* (?:сводк\w*|итог\w*)|итоги дня|итог дня|что я (?:сегодня )?успел|как прош[её]л день)"#) != nil {
            let summary = Planner.eveningSummary(records, now: now)
            if let row = summary.movable { follow = .move(row.id, row.revision, "", "по итогам дня") }
            return .reply(summary.text)
        }
        if Self.isAgendaQuery(q) {
            let date = q.contains("завтра") ? Schedule.day(now, plus: 1) : now
            let agenda = Planner.plan(records, date: date, days: q.contains("недел") ? 7 : 1, now: now)
            if !agenda.missingDurations.isEmpty { follow = .planDurations(agenda.missingDurations, nil) }
            return .reply(agenda.text)
        }
        if let fields = match(#"^(?:я )?(?:свободен|свободна|могу заниматься|планируй (?:мой )?день|рабочий день|доступен) (?:каждый день )?с (\d{1,2}:\d\d) до (\d{1,2}:\d\d)(?:,? (?:перерыв|буфер) (\d+) мин\w*)?$"#) {
            if confidential { return .reply("Менять общие границы дня можно после выхода из режима щита.") }
            guard let from = Intent.due("сегодня " + fields[0], now: now), let to = Intent.due("сегодня " + fields[1], now: now)
            else { return .reply("Укажите начало и конец дня в формате ЧЧ:ММ.") }
            let old = records.first { $0.current?.rules != nil }
            var rules = old?.current?.rules ?? DayRules()
            rules.from = Schedule.minute(from)
            rules.until = Schedule.minute(to)
            if let gap = Int(fields[2]) { rules.buffer = gap }
            var draft = old?.current ?? Draft("Доступность на каждый день", kind: .rules)
            draft.rules = rules
            draft.localContext = false
            draft.category = .routine
            return candidate(draft, old)
        }
        let beforeTime = match("^(?:у меня )?(" + date + #") (?:у меня )?(.+?) с (\d{1,2}:\d\d) до (\d{1,2}:\d\d)$"#)
        if let c = beforeTime.map({ [$0[0], $0[2], $0[3], $0[1]] }) ?? match("^(?:у меня )?(" + date + #") (?:у меня )?(?:с )?(\d{1,2}:\d\d)\s*(?:до|–|—|-)\s*(\d{1,2}:\d\d)[ ,]+(.+)$"#) {
            guard let at = Intent.due(c[0] + " " + c[1], now: now), let end = Intent.due(c[0] + " " + c[2], now: now),
                  end > at else { return .reply("Уточните время начала и окончания в пределах одного дня.") }
            let title = c[3].normalized
            let rest = title.contains("отдых") || title.contains("обед")
            let flexible = title.contains("гибк") || title.contains("можно перенести") ||
                title.contains("необязательн") || title.contains("не обязательн")
            let hard = (!flexible && title.contains("обязательн")) || title.contains("экзамен") ||
                title.contains("фиксирован") || title.contains("нельзя перенести")
            var d = Draft(c[3], kind: .task)
            d.booking = Booking(Int(end.timeIntervalSince(at)/60), start: at, type: rest ? .rest : hard ? .fixed : .flexible)
            if let travel = Intent.capture(#"дорог\w*\s+(\d{1,3})\s*мин"#, title) { d.booking?.travel = Int(travel[0]) ?? 0 }
            if Intent.capture(#"\bпар[аыу]\b"#, title) != nil || title.contains("экзамен") || title.contains("лекци") { d.category = .education }
            if title.contains("борьб") || title.contains("трениров") { d.category = .sport }
            if title.contains("собеседован") || title.contains("интервью") { d.category = .career }
            if !rest && hard == flexible {
                follow = .classify(d)
                return .reply("«\(d.text)» — обязательное событие или его можно перенести?")
            }
            return candidate(d)
        }
        if let c = match(#"^(?:поставь|планируй|запланируй|начни) (?:задачу )?(.+?) (?:только )?после (?:выполнения |задачи )?(.+)$"#) {
            guard let target = Self.task(c[0], records: records), var draft = target.current,
                  let before = Self.task(c[1], records: records), target.id != before.id else {
                return .reply("Какие две открытые задачи связать? Укажите названия или номера из списка.")
            }
            guard draft.booking != nil else { return .reply("Сначала укажите длительность этой задачи.") }
            guard draft.booking?.fixed != true else { return .reply(DomainError.fixed.title) }
            guard draft.booking?.start == nil else { return .reply("Сначала снимите время начала гибкого блока в редакторе.") }
            draft.booking?.after = before.id
            return candidate(draft, target)
        }
        if let c = match(#"^(?:я )?(?:закончил|закончила|сделал|сделала|выполнил|выполнила|готово)[ :,]+(.+)$"#) {
            guard let row = Self.task(c[0], records: records), var d = row.current else {
                return .reply("Какую задачу отметить выполненной? Укажите точное название или номер из списка.")
            }
            d.done = true
            return candidate(d, row)
        }
        if let c = match(#"^(?:перенеси|измени|сдвинь) (?:срок|дедлайн) (?:задачи )?(.+?) на (.+)$"#) {
            guard let row = Self.task(c[0], records: records), var draft = row.current,
                  let deadline = Intent.due(c[1], now: now) else { return .reply("Для какой задачи и к какому сроку?") }
            draft.due = deadline
            if let end = draft.booking?.end, end > deadline { return .reply("Сначала перенесите блок до нового срока.") }
            return candidate(draft, row)
        }
        if let c = match(#"^(?:я )?(не успел[а]?|не вышло|найди время для|подбери время для|перенеси|передвинь|отложи) (?:задачу )?(.+?)(?: на ("# + date + #"(?: (?:в )?\d{1,2}:\d\d)?))?(?:,? (из-за .+|потому что .+))?$"#) {
            guard let r = Self.task(c[1], records: records), let d = r.current else {
                return .reply("Уточните название или номер задачи из списка. Какие обстоятельства изменились?")
            }
            if d.booking == nil && q.hasPrefix("перенеси задачу ") {
                return Intent.parse(input, in: records, now: now, deviceOnly: confidential)
            }
            if d.booking?.fixed == true { return .reply(DomainError.fixed.title) }
            let reason = c[3].isEmpty ? "по вашей просьбе" : c[3]
            if d.booking == nil {
                follow = .move(r.id, r.revision, c[2], reason)
                return .reply("Сколько времени нужно на «\(d.text)»?")
            }
            if c[0].normalized.hasPrefix("не ") && c[3].isEmpty && c[2].isEmpty {
                follow = .move(r.id, r.revision, "", reason)
                return .reply("Что помешало? На какой день перенести «\(d.text)»? Например, «из-за поездки, завтра в 15:00».")
            }
            return chooseTime(r, minutes: nil, when: c[2], reason: reason)
        }
        if match(#"^(?:мне )?(?:нужно|надо|хочу) (?:просто )?(?:отдохнуть|выдохнуть|передохнуть|побыть одному|поспать)\b"#) != nil { return .chat }
        if let c = match(#"^(?:мне |я )?(?:нужно|надо|необходимо|хочу успеть|должен|должна|планирую|не забыть) (.+)$"#) {
            var title = c[0]
            var duration: Int?
            if let parts = Intent.capture(#"^(.+?)(?:[, ]+| — )(?:это )?(?:займет |займёт |на |около |нужно |примерно )?("# + Self.durationPattern + #"(?:\s*\d{1,2}\s*мин\w*)?|полтора часа|полчаса|час с половиной)$"#, title) {
                title = Self.clean(parts[0])
                duration = Self.minutes(parts[1])
            }
            var due: Date?
            if let parts = Intent.capture(#"^(.+?) (?:к |до |на )?("# + date + #"(?: .*)?)$"#, title) {
                guard let deadline = Intent.due(parts[1].replacingOccurrences(of: " к ", with: " в "), now: now) else { return .reply("Уточните дату или время срока.") }
                due = deadline
                title = parts[0]
            } else if title.normalized.contains(" до ") { return .reply("К какой дате и времени это нужно сделать? Уточните задачу со сроком.") }
            var d = Draft(Self.clean(title), kind: .task)
            d.due = due
            if let duration { d.booking = Booking(duration) }
            else {
                follow = .duration(d)
                return .reply("Сколько времени заложить на «\(d.text)»? Например, 40 минут.")
            }
            return candidate(d)
        }
        if q.contains("не успел выполнить план") || q == "не успел" {
            return .reply("Что помешало выполнить план? Уточните задачу и причину, чтобы подобрать другое окно.")
        }
        return Intent.parse(input, in: records, now: now, deviceOnly: confidential)
    }
}
