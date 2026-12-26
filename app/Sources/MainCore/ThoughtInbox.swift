import Foundation
import MainDomain

/// Volatile capture. Opening this card does not store a note, issue a tool
/// call, invoke a model or put the captured text in chat history.
package struct ThoughtCaptureRequest: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let text: String
    package let capturedAt: Date

    package init(text: String = "", capturedAt: Date = Date(), id: UUID = UUID()) {
        self.id = id
        self.text = text
        self.capturedAt = capturedAt
    }
}

/// Only an explicit inbox command enters the capture channel. A malformed
/// inbox command is still reserved locally: never send its private text to a
/// provider while trying to figure out an intended operation.
package enum ThoughtCaptureCommand {
    private static let lead = #"^(?:(?:так|ну|мэйн|майн|слушай|пожалуйста|давай|ладно|короче|ага)[,!. ]+)*"#
    private static let inbox = #"(?:инбокс(?: мыслей)?|inbox)"#
    private static let write = #"(?:добавь|запиши|записать|сохрани|сохранить|занеси|внеси|положи|закинь|захвати)"#
    private static let prefix = lead + "(?:/(?:мысль|инбокс|inbox)|" + write + #"(?:\s+(?:эту\s+)?(?:мысль|идею|заметку))?\s+в\s+"# + inbox + "|в " + inbox + "|" + write + #"\s+(?:эту\s+)?(?:мысль|идею|заметку)"# + ")"

    package static let instruction = "Открой «Инбокс мыслей» или скажи «Запиши в инбокс мыслей: …». Текст останется в локальном черновике, пока не выберешь тип и не подтвердишь сохранение."

    package static func matches(_ source: String) -> Bool {
        Intent.capture(#"(?:^|\s|[«\"])/(?:мысль|инбокс|inbox)(?:\b|$)"#, source) != nil ||
            Intent.capture(#"\b"# + write + #"\b(?:[^\n;?]{0,80})\bв\s+"# + inbox + #"\b"#, source) != nil ||
            Intent.capture(prefix + #"(?:[: ,]+|$)"#, source.trimmingCharacters(in: .whitespacesAndNewlines)) != nil ||
            Intent.capture(lead + inbox + #"(?:\s*[:]|$)"#, source.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    package static func request(_ source: String, now: Date = Date()) -> ThoughtCaptureRequest? {
        guard matches(source), source.count <= 1400,
              let fields = Intent.capture(prefix + #"(?:[: ,]+([\s\S]*))?$"#, source.trimmingCharacters(in: .whitespacesAndNewlines)) ??
                Intent.capture(lead + inbox + #"(?:\s*:\s*([\s\S]*))?$"#, source.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        let text = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare inbox command legitimately opens an empty capture card.
        guard text.count <= 1200, text.utf8.count <= 9600,
              !text.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 10 }) else { return nil }
        return .init(text: text, capturedAt: now)
    }
}

package enum ThoughtDestination: String, CaseIterable, Identifiable, Sendable {
    case task = "Задача"
    case note = "Заметка"
    case event = "Событие"
    package var id: String { rawValue }
    package var verb: Verb { self == .note ? .remember : .createTask }
    package var description: String {
        switch self {
        case .task: "Отдельное открытое дело, срок можно указать явно."
        case .note: "Личная запись со слов владельца, без обязательства что-то сделать."
        case .event: "Фиксированный блок в локальном плане; время и длительность обязательны."
        }
    }
}

package struct ThoughtSuggestion: Equatable, Sendable {
    package let destination: ThoughtDestination
    package let reason: String

    package static func analyze(_ text: String) -> Self {
        let q = text.normalized
        let event = Intent.capture(#"\b(?:встреч[аиу]|созвон\w*|собеседован\w*|экзамен\w*|лекци\w*|заняти\w*|тренировк\w*|прием\w*|встретиться|сходить|поехать|посетить|пойти)\b"#, q) != nil
        let time = Intent.capture(#"\b(?:сегодня|завтра|послезавтра|в понедельник|во вторник|в среду|в четверг|в пятницу|в субботу|в воскресенье|в \d{1,2}:\d{2}|в \d{1,2} (?:утра|вечера|дня)|\d{4}-\d{2}-\d{2}|\d{2}\.\d{2}\.\d{4})\b"#, q) != nil
        let quotedOrHypothetical = Intent.capture(#"(?:^|\s)(?:если бы|возможно|наверное|может быть|идея|мысль|набросок|предположение)\b"#, q) != nil
        let obligation = Intent.capture(#"\b(?:надо|нужно|необходимо|должен|должна|обещал[а]?|обещаю|обязался|обязалась|не забыть|сделаю|подготовлю|проверю|закончу|отправлю|сдам|куплю|планирую)\b"#, q) != nil
        if quotedOrHypothetical || text.contains(where: { "«»\"".contains($0) }) {
            return .init(destination: .note, reason: "Похоже на мысль или предположение — не превращаем её автоматически в обязательство.")
        }
        let eventAsContext = Intent.capture(#"\b(?:до|перед|после)\s+(?:встреч\w*|созвон\w*|собеседован\w*|экзамен\w*|лекци\w*|тренировк\w*)\b"#, q) != nil
        if event && time && !eventAsContext {
            return .init(destination: .event, reason: "В тексте упоминаются мероприятие и время. Сверь начало и длительность перед сохранением.")
        }
        if obligation {
            return .init(destination: .task, reason: "Фраза похожа на обещание или намерение сделать конкретное дело.")
        }
        if event {
            return .init(destination: .event, reason: "В тексте упоминается возможное мероприятие. Сначала уточни время и длительность.")
        }
        return .init(destination: .note, reason: "Явного обязательства или точного события нет. Сохрани мысль без срока или выбери другой тип.")
    }
}

package enum ThoughtInboxIssue: String, Error, LocalizedError {
    case empty = "Введи или надиктуй текст мысли."
    case length = "Заметка — до 1200 символов, задача и событие — до 180 символов в одной строке."
    case choose = "Выбери, что именно сохранить: задачу, заметку или событие."
    case deadline = "Укажи срок в форме «завтра», «2027-01-20 в 17:00» или очисть поле."
    case start = "Для события укажи будущую дату и точное время, например «завтра в 15:00»."
    case duration = "Укажи длительность события целым числом от 5 до 720 минут."
    case travel = "Если нужна дорога, укажи от 0 до 180 минут в каждую сторону."
    case secret = "В тексте похожие на учётные данные или токен сведения. Удали их из черновика."
    case grants = "Сохранение этого типа или категории отключено в настройках прав MAIN."
    case invalid = "Проверь параметры записи. Ничего не сохранено."
    package var errorDescription: String? { rawValue }
}

/// Editable proposal. No dates, lengths, categories or facts are inferred
/// except an explicitly written date/time extracted into visible form fields.
/// Each save is still a normal Workspace review and explicit confirmation.
package struct ThoughtInboxForm: Equatable, Sendable {
    package var text: String
    package var destination: ThoughtDestination?
    package var category = MemoryCategory.general
    package var deadline = ""
    package var start = ""
    package var duration = ""
    package var travelOut = ""
    package var travelBack = ""
    package var allowLocalContext = false
    package let capturedAt: Date

    package init(_ request: ThoughtCaptureRequest) {
        text = request.text
        capturedAt = request.capturedAt
    }

    package var suggestion: ThoughtSuggestion { ThoughtSuggestion.analyze(text) }

    private static let day = #"(?:сегодня|завтра|послезавтра|\d{4}-\d{2}-\d{2}|\d{2}\.\d{2}\.\d{4})"#
    private static let clock = #"\d{1,2}:\d{2}"#

    /// Prefill only an unambiguous date explicitly marked as a deadline, or
    /// explicit event start and duration. Every extracted parameter is visible
    /// and editable; absent or ambiguous parameters remain empty.
    package mutating func choose(_ kind: ThoughtDestination) {
        destination = kind
        let q = text.normalized
        if kind == .task, deadline.isEmpty {
            let matches = Conversation.spans(#"\b(?:до|к)\s+("# + Self.day + #"(?:\s+в\s+"# + Self.clock + #")?)\b"#, q)
            if matches.count == 1 { deadline = matches[0][0] }
        }
        if kind == .event {
            if start.isEmpty {
                let matches = Conversation.spans(#"\b("# + Self.day + #"\s+в\s+"# + Self.clock + #")\b"#, q)
                if matches.count == 1 { start = matches[0][0] }
            }
            if duration.isEmpty {
                let matches = Conversation.spans(#"\b(?:длительность|длится|продлится|займет)\s+(\d{1,3})\s*(?:минут[ыуа]?|мин)\b"#, q)
                if matches.count == 1 { duration = matches[0][0] }
            }
        }
    }

    private static func mayContainSecret(_ text: String) -> Bool {
        Intent.capture(#"(?i)(?:-----BEGIN [\w ]*PRIVATE KEY|(?:api[_-]?key|password|authorization|access_token|refresh_token|token|secret|пароль|токен)\s*[\"']?\s*[:=]|bearer\s+\S{8,}|(?:AIza|sk-|ghp_|github_pat_)[a-z0-9._-]{12,})"#, text) != nil
    }

    private static func due(_ raw: String, at now: Date, exactTime: Bool) -> Date? {
        let q = raw.normalized
        let pattern = exactTime ? "^" + day + #"\s+(?:в\s+)?"# + clock + "$" :
            "^(?:(?:до|к|на) +)?" + day + #"(?:\s+(?:в\s+)?"# + clock + ")?$"
        guard Intent.capture(pattern, q) != nil else { return nil }
        let value = q.replacingOccurrences(of: #"^(?:до|к|на) +"#, with: "", options: .regularExpression)
        return Intent.due(value, now: now)
    }

    private static func minutes(_ raw: String, range: ClosedRange<Int>, empty: Int? = nil) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return empty }
        guard value.count <= 3, value.allSatisfy(\.isNumber), let n = Int(value), range.contains(n) else { return nil }
        return n
    }

    package func makeDraft(grants: Grants, now: Date = Date()) throws -> Draft {
        guard let destination else { throw ThoughtInboxIssue.choose }
        guard grants.permits(destination.verb), !grants.blockedWrites.contains(category) else { throw ThoughtInboxIssue.grants }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ThoughtInboxIssue.empty }
        let limit = destination == .note ? 1200 : 180
        guard value.count <= limit, value.utf8.count <= limit * 8,
              destination == .note || !value.contains(where: \.isNewline),
              !value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 10 }) else { throw ThoughtInboxIssue.length }
        guard !Self.mayContainSecret(value) else { throw ThoughtInboxIssue.secret }
        // A note is a literal owner's account, not a purported verified fact.
        // An event is a fixed local task block, never an external calendar write.
        var result = Draft(value, kind: destination == .note ? .summary : .task)
        result.category = category
        result.source = "Инбокс мыслей · со слов владельца"
        result.observed = capturedAt
        result.sensitivity = .device
        result.audience = nil
        result.localContext = allowLocalContext
        if destination == .task, !deadline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let due = Self.due(deadline, at: capturedAt, exactTime: false) else { throw ThoughtInboxIssue.deadline }
            result.due = due
        }
        if destination == .event {
            guard let startAt = Self.due(start, at: capturedAt, exactTime: true), startAt > now else { throw ThoughtInboxIssue.start }
            guard let minutes = Self.minutes(duration, range: 5...720) else { throw ThoughtInboxIssue.duration }
            guard let outbound = Self.minutes(travelOut, range: 0...180, empty: 0),
                  let inbound = Self.minutes(travelBack, range: 0...180, empty: 0) else { throw ThoughtInboxIssue.travel }
            result.booking = Booking(minutes, start: startAt, type: .fixed)
            result.booking?.travel = outbound
            if outbound != inbound { result.booking?.returnTravel = inbound }
        }
        do { try result.validate() }
        catch { throw ThoughtInboxIssue.invalid }
        return result
    }
}
