import Foundation
import MainDomain

package enum Modules {
    package static func detail(_ d: Draft) -> String {
        var lines: [String] = []
        if let b = d.booking {
            lines.append("\(b.type.rawValue) · \(b.minutes) мин · дорога \(b.travel) мин в каждую сторону")
            if let at = b.start, let end = b.end { lines.append(Intent.dateText(at) + " – " + Planner.time(end)) }
            else { lines.append("Окно пока не выбрано") }
            if let id = b.after { lines.append("После выполнения задачи #" + id.uuidString.prefix(6).lowercased()) }
            if let date = b.earliest { lines.append("Не раньше " + Intent.dateText(date)) }
            if !b.reason.isEmpty { lines.append("Причина · " + b.reason) }
        }
        if let r = d.rules {
            lines += ["Каждый день \(Planner.clock(r.from))–\(Planner.clock(r.until)) МСК",
                      "Буфер \(r.buffer) мин · до \(r.maximum) гибких блоков · фокус «\(r.focus.rawValue)»"]
        }
        if let c = d.course {
            lines += [c.formula, "Шкала \(c.scale) · порог \(c.threshold.isEmpty ? "?" : c.threshold) · \(c.rounding?.rawValue ?? "округление неизвестно")",
                      c.result.message, "Подготовка · " + c.studyPlan]
            if let deadline = c.deadline { lines.append("Дедлайн · " + Intent.dateText(deadline)) }
        }
        if let job = d.vacancy {
            lines += [job.stage.rawValue + " · приоритет " + job.priority.rawValue, job.stack,
                      job.format.rawValue + (job.level.isEmpty ? "" : " · " + job.level), job.url,
                      job.checked.map { "Дата проверки со слов владельца · " + Intent.dateText($0) } ?? "Проверка источника не отмечена"]
            if let deadline = job.deadline { lines.append("Срок · " + Intent.dateText(deadline)) }
            if !job.letter.isEmpty { lines.append("Черновик без отправки\n" + job.letter) }
        }
        if let w = d.training {
            lines.append("Со слов владельца · " + Intent.dateText(d.observed))
            lines.append(w.minutes.map { "\($0) мин" } ?? "Длительность не указана")
            for (name, value) in [("Приёмы", w.techniques), ("Позиции", w.positions), ("Получилось", w.success),
                                  ("Трудности", w.difficulty), ("Следующий раз", w.next)] where !value.isEmpty {
                lines.append(name + " · " + value)
            }
            lines.append("Нагрузка \(w.load.map(String.init) ?? "?")/10 · восстановление \(w.recovery.map(String.init) ?? "?")/10")
            if w.next.isEmpty { lines.append("Предложение · " + w.focus) }
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    package static func skillMatch(_ job: Vacancy, records: [Record]) -> (known: [String], check: [String]) {
        let skills = Set(records.compactMap { item -> String? in
            guard let d = item.current, d.kind == .fact, d.category == .career,
                  d.topic.normalized == "навык", d.confidence == .verified,
                  d.sensitivity == .ordinary, d.review.map({ $0 > Date() }) ?? true else { return nil }
            return d.text.normalized
        })
        return (job.skills.filter { skills.contains($0.normalized) }, job.skills.filter { !skills.contains($0.normalized) })
    }

    package static func advice(_ d: Draft, records: [Record]) -> String {
        guard let job = d.vacancy else { return "" }
        let match = skillMatch(job, records: records)
        let known = match.known.isEmpty ? "Совпадения пока не подтверждены." : "Подтверждённые навыки · " + match.known.joined(separator: ", ")
        let prepare = match.check.isEmpty ? "Подготовить пример решения задачи для интервью." :
            "Уточнить опыт и подготовить примеры · " + match.check.joined(separator: ", ")
        return known + "\n" + prepare
    }

    package static func letter(_ d: Draft, records: [Record]) -> String {
        guard d.vacancy != nil else { return "" }
        let skills = d.vacancy?.skills.prefix(3).joined(separator: ", ") ?? ""
        let interest = skills.isEmpty ? "Какие задачи предстоит решать в команде?" :
            "Хотелось бы узнать, как команда использует \(skills) в работе."
        return "Здравствуйте! Меня заинтересовала позиция «\(d.text)». \(interest) Подскажите, пожалуйста, какие этапы отбора предусмотрены и можно ли познакомиться с примером практической задачи?"
    }

    package static func preparation(_ row: Record, minutes: Int, records: [Record]) throws -> Draft {
        // A restored record may have the same ID and revision with withdrawn
        // permissions. Only use the exact source from the current workspace.
        guard records.contains(row), let source = row.current, source.active,
              source.review.map({ $0 > Date() }) ?? true else { throw DomainError.missing }
        var d = Draft("", kind: .task)
        d.source = "План · " + source.kind.rawValue + " " + Intent.reference(row)
        d.category = source.category
        d.sensitivity = source.sensitivity
        d.localContext = source.localContext
        d.booking = Booking(minutes)
        d.booking?.related = row.id
        d.booking?.relatedRevision = row.revision
        if let c = source.course {
            d.text = "Подготовка по предмету «" + source.text + "»"
            d.booking?.reason = String(c.studyPlan.prefix(240))
            d.due = c.deadline
        } else if let job = source.vacancy {
            guard job.stage != .closed && job.stage != .offer else { throw DomainError.invalid }
            d.text = "Подготовка к интервью · " + source.text
            d.booking?.reason = "Подготовить примеры по требованиям позиции"
            d.priority = job.priority
            d.due = job.deadline
        } else if source.kind == .goal {
            d.text = "Шаг к цели · " + source.text
            d.booking?.reason = "Время для долгосрочной цели"
            d.localContext = false
        } else if let w = source.training {
            d.text = "Борьба · " + String(w.focus.prefix(160))
            d.booking?.reason = "Цель тренировки от " + Intent.dateText(source.observed)
        } else { throw DomainError.invalid }
        d.text = String(d.text.prefix(180))
        try d.validate()
        return d
    }
}
