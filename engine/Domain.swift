import Foundation

package enum DomainError: String, Error, Codable, Sendable {
    case fixed, collision, outside, dependency, epoch, throttled
    case storage, damaged, forbidden, invalid, conflict, unavailable, duplicate, expired, pending, limit, missing

    package var title: String {
        switch self {
        case .epoch: "База восстановлена или заменена. Синхронизация остановлена. Сохраните локальные изменения и подключите новую реплику."
        case .throttled: "Слишком много запросов. Повторите синхронизацию позже."
        case .dependency: "Проверьте порядок задач. Сначала завершите предыдущую задачу или снимите зависимость в редакторе."
        case .fixed: "Обязательный блок или отдых нельзя перенести. Для отмены нужно отдельное удаление."
        case .collision: "Время занято с учётом дороги и перерыва. Проверьте план и выберите другое окно."
        case .outside: "Блок выходит за доступное время или срок. Проверьте длительность и границы дня."
        case .forbidden: "Нет разрешения для этой операции."
        case .invalid: "Проверьте поля и источник. Для гипотезы нужен способ проверки."
        case .conflict: "Версия изменилась. Сравните с сохранённой записью."
        case .unavailable: "Нет связи с локальным сервером."
        case .duplicate: "Такая запись уже существует."
        case .expired: "Срок подтверждения истёк. Проверьте действие заново."
        case .pending: "Сначала синхронизируйте изменения этой записи."
        case .limit: "Превышен лимит тестового профиля."
        case .missing: "Запись не найдена или удалена."
        case .damaged: "Проверка целостности не пройдена. Данные не заменены."
        case .storage: "Не удалось открыть хранилище. Проверьте Связку ключей и доступ к папке."
        }
    }
}

package enum MemoryCategory: String, Codable, CaseIterable, Sendable {
    case general = "Личное", education = "Учёба", career = "Карьера", projects = "Проекты"
    case sport = "Спорт", routine = "Распорядок", values = "Предпочтения", finance = "Финансы"
    case feelings = "Самочувствие", relationships = "Отношения"
}

package enum Kind: String, Codable, CaseIterable, Sendable {
    case course = "Предмет", job = "Вакансия", workout = "Тренировка"
    case rules = "Границы дня"
    case fact = "Факт", hypothesis = "Гипотеза", goal = "Цель", preference = "Предпочтение"
    case event = "Событие", summary = "Резюме", task = "Задача"
}

package enum Confidence: String, Codable, CaseIterable, Sendable {
    case reported = "Со слов владельца", verified = "Подтверждено", tentative = "Предположение"
    case disputed = "Оспорено", outdated = "Устарело"
}

package enum Sensitivity: String, Codable, CaseIterable, Sendable {
    case ordinary = "Обычная", sensitive = "Чувствительная", device = "Только на Mac"
}

package enum Priority: String, Codable, CaseIterable, Sendable {
    case low = "Низкий", normal = "Обычный", high = "Высокий"
}

package enum Origin: String, Codable, Sendable {
    case integration = "Тестовая интеграция"
    case model = "Предложение ИИ"
    case automaticMemory = "Автопамять"
    case editor = "Редактор", dialogue = "Диалог", profile = "Импорт", queue = "Очередь"
}

package struct Draft: Codable, Equatable, Sendable {
    package var text: String
    package var kind: Kind
    package var category: MemoryCategory = .general
    package var source = "Со слов владельца"
    package var topic = ""
    package var confidence: Confidence = .reported
    package var sensitivity: Sensitivity = .ordinary
    package var verification = ""
    package var observed = Date()
    package var review: Date?
    package var due: Date?
    package var priority: Priority = .normal
    package var done = false
    // An ordinary entry needs a separate, registration-specific opt-in to be sent to a model.
    package var audience: String?
    package var localContext = true
    package var course: Course?
    package var vacancy: Vacancy?
    package var training: Training?
    package var booking: Booking?
    package var rules: DayRules?
    package var derivedFrom: [UUID] = []

    package init(_ text: String = "", kind: Kind = .fact) {
        self.text = text
        self.kind = kind
        if kind == .hypothesis { confidence = .tentative }
    }

    package var active: Bool { confidence != .outdated && confidence != .disputed && !done }
    package var isTask: Bool { kind == .task }

    package func validate() throws {
        func valid(_ field: String, limit: Int, optional: Bool = false) -> Bool {
            let clean = field.trimmingCharacters(in: .whitespacesAndNewlines)
            return (optional || !clean.isEmpty) && field.count <= limit && field.utf8.count <= limit * 8 &&
                !field.unicodeScalars.contains { $0.value < 32 && $0.value != 10 }
        }
        guard valid(text, limit: isTask ? 180 : 1200), valid(source, limit: 180),
              valid(topic, limit: 90, optional: true), valid(verification, limit: 300, optional: true),
              derivedFrom.count <= 8, Set(derivedFrom).count == derivedFrom.count,
              [observed, review, due].compactMap({ $0 }).allSatisfy({ (0...7258118400).contains($0.timeIntervalSince1970) })
        else { throw DomainError.invalid }
        if let audience {
            guard sensitivity == .ordinary, audience.count == 64, audience.allSatisfy(\.isHexDigit),
                  ![.finance, .feelings, .relationships].contains(category) else { throw DomainError.forbidden }
        }
        try validateActivity()
        guard (kind == .rules) == (rules != nil), isTask || booking == nil else { throw DomainError.invalid }
        if let rules {
            try rules.validate()
            guard category == .routine, sensitivity != .device, audience == nil, !localContext, derivedFrom.isEmpty,
                  confidence == .reported, review == nil else { throw DomainError.invalid }
        }
        if let booking {
            try booking.validate()
            if booking.related != nil && audience != nil { throw DomainError.forbidden }
        }
        if isTask {
            guard !text.contains("\n"), confidence == .reported, verification.isEmpty,
                  topic.isEmpty, derivedFrom.isEmpty, review == nil else { throw DomainError.invalid }
        } else {
            guard due == nil, !done, priority == .normal else { throw DomainError.invalid }
            if kind == .hypothesis {
                guard [.tentative, .disputed, .outdated].contains(confidence),
                      valid(verification, limit: 300) else { throw DomainError.invalid }
            } else if confidence == .tentative || !verification.isEmpty { throw DomainError.invalid }
        }
    }
}

package struct Version: Codable, Equatable, Sendable {
    package let number: Int
    package let saved: Date
    package let origin: Origin
    package let data: Draft
}

package struct Record: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let owner: UUID
    package let created: Date
    package var updated: Date
    package var revision: Int
    package var cursor: Int
    package var history: [Version]
    package var current: Draft? { history.last?.data }
    package var deleted: Bool { history.isEmpty }

    // Backup content predates possible deletions, access revocations and account changes.
    // Keep version identity and provenance, but require a new grant before personalization.
    package mutating func clearRestoredPermissions() {
        history = history.map { version in
            var data = version.data
            data.localContext = false
            data.audience = nil
            return Version(number: version.number, saved: version.saved, origin: version.origin, data: data)
        }
    }
}

package enum Verb: String, Codable, Sendable {
    case remember = "Записать в память", revise = "Изменить запись", forget = "Удалить из памяти"
    case createTask = "Создать задачу", editTask = "Изменить задачу", removeTask = "Удалить задачу"
    package var deleting: Bool { self == .forget || self == .removeTask }
    package var creating: Bool { self == .remember || self == .createTask }
    package var task: Bool { [.createTask, .editTask, .removeTask].contains(self) }
}

package struct Mutation: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let target: UUID
    package let expected: Int
    package let verb: Verb
    package let data: Draft?
    package let origin: Origin

    package init(_ verb: Verb, data: Draft? = nil, existing: Record? = nil, origin: Origin = .editor,
                 id: UUID = UUID(), target: UUID = UUID()) {
        self.id = id
        self.verb = verb
        self.target = existing?.id ?? target
        expected = existing?.revision ?? 0
        self.data = data
        self.origin = origin
    }
}

package struct Grants: Codable, Equatable, Sendable {
    package var memory: Bool
    package var tasks: Bool
    package var blockedWrites: Set<MemoryCategory> = []
    package var blockedContext: Set<MemoryCategory> = []
    package init(memory: Bool = true, tasks: Bool = true) { self.memory = memory; self.tasks = tasks }
    package func restricted(by other: Grants) -> Grants {
        var effective = Grants(memory: memory && other.memory, tasks: tasks && other.tasks)
        effective.blockedWrites = blockedWrites.union(other.blockedWrites)
        effective.blockedContext = blockedContext.union(other.blockedContext)
        return effective
    }
    package func permits(_ verb: Verb) -> Bool { verb.task ? tasks : memory }
    package func permits(_ op: Mutation, prior: Draft?) -> Bool {
        guard permits(op.verb) else { return false }
        // Category restrictions never prevent the owner from erasing a record.
        guard let draft = op.data else { return true }
        return !blockedWrites.contains(draft.category) &&
            (prior.map { !blockedWrites.contains($0.category) } ?? true)
    }
}

package enum Outcome: String, Codable, Sendable {
    case committed = "Сохранено", cancelled = "Отменено", denied = "Запрещено"
    case pending = "В очереди", conflict = "Конфликт", expired = "Истекло", discarded = "Отброшено"
}

package struct Audit: Codable, Identifiable, Sendable {
    package let id: UUID
    package let operation: UUID
    package let verb: Verb
    package let origin: Origin
    package let timestamp: Date
    package let result: Outcome

    package init(_ operation: Mutation, _ result: Outcome, at: Date = Date()) {
        id = UUID()
        self.operation = operation.id
        verb = operation.verb
        origin = operation.origin
        timestamp = at
        self.result = result
    }
}

package struct Snapshot: Codable, Sendable {
    package let owner: UUID
    package var cursor: Int
    package var records: [Record]
    package var events: [Audit]
    package init(owner: UUID, cursor: Int = 0, records: [Record] = [], events: [Audit] = []) {
        self.owner = owner
        self.cursor = cursor
        self.records = records
        self.events = events
    }
    package func record(_ id: UUID) -> Record? { records.first { $0.id == id } }
    package mutating func log(_ event: Audit) { events = [event] + events.prefix(199) }
}
