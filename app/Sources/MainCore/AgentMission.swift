import Foundation
import MainDomain

/// M6.0: an explicit, local bounded mission. Model suggestions are task titles,
/// never executable calls or authority. A user-reviewed batch can create several
/// device-only records / fixed blocks and link them to an explicitly chosen project.
package struct AgentMissionRequest: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let goal: String
    package let executeRequested: Bool
    package init(goal: String = "", executeRequested: Bool = false) { self.goal = goal; self.executeRequested = executeRequested }

    package static func matches(_ source: String) -> Bool {
        let q = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.range(of: #"^(?:/агент|/поручение|выполни поручение|поручение для мэйна|поручение)(?:\b|$)"#, options: .regularExpression) != nil { return true }
        // The normal chat can route multiple fully explicit local create
        // commands without the user memorizing a slash command.
        if q.range(of: #"^(?:создай|добавь)\s+(?:новый\s+)?проект\b"#, options: .regularExpression) != nil { return true }
        guard q.count <= 1200, q.contains(";") || q.contains("\n") || q.contains(" затем ") || q.contains(" потом ") || q.contains(" и ") else { return false }
        if let plan = try? AgentMissionDraft.literalPlan(source) { return plan.projectTitle != nil || plan.steps.count >= 2 }
        return false
    }
    package static func parse(_ source: String) -> Self? {
        guard matches(source), source.utf8.count <= 8_000 else { return nil }
        let range = source.range(of: #"^\s*(?:/агент|/поручение|выполни поручение|поручение для мэйна|поручение)\b[\s:,-]*"#,
                                       options: [.regularExpression, .caseInsensitive])
        let goal = (range.map { String(source[$0.upperBound...]) } ?? source).trimmingCharacters(in: .whitespacesAndNewlines)
        guard goal.count <= 1200, !AgentMissionDraft.suspect(goal),
              goal.range(of: #"^(?:создай|добавь)\s+(?:новый\s+)?проект\s*[: ]*$"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let execute = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("выполни поручение") || range == nil
        return .init(goal: goal, executeRequested: execute)
    }
}

package enum AgentMissionIssue: String, Error, LocalizedError, Sendable {
    case ambiguous = "Не удалось безопасно разобрать все шаги. Уточни каждое действие или составь черновик вручную."
    case invalid = "Проверь названия, сроки и длительность шагов."
    case limit = "За одно поручение можно создать не более шести записей."
    case secret = "В поручении похожие на секрет сведения. Удали их."
    case malformed = "Локальная модель вернула неподдерживаемый план. Никаких записей не создано."
    package var errorDescription: String? { rawValue }
}

package struct AgentMissionStep: Identifiable, Equatable, Sendable {
    package let id: UUID
    package var title: String
    package var destination: ThoughtDestination
    package var category: MemoryCategory = .general
    package var deadline: String = ""
    package var start: String = ""
    package var duration: String = ""
    package var fromModel: Bool
    package init(title: String = "", destination: ThoughtDestination = .task, fromModel: Bool = false, id: UUID = UUID()) {
        self.id = id; self.title = title; self.destination = destination; self.fromModel = fromModel
    }

    package func draft(grants: Grants, now: Date) throws -> Draft {
        guard !AgentMissionDraft.suspect(title) else { throw AgentMissionIssue.secret }
        var form = ThoughtInboxForm(.init(text: title, capturedAt: now))
        // Do not infer fields here. The exact user-edited review is authoritative.
        form.destination = destination; form.category = category
        form.deadline = deadline; form.start = start; form.duration = duration
        form.allowLocalContext = false
        var result = try form.makeDraft(grants: grants, now: now)
        if destination == .task, !duration.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let minutes = Int(duration), (5...720).contains(minutes) else { throw AgentMissionIssue.invalid }
            result.booking = Booking(minutes)
        }
        if let due = result.due, due <= now { throw AgentMissionIssue.invalid }
        result.source = fromModel ? "Поручение · предложение локальной модели, одобрено владельцем" : "Поручение · слова владельца"
        // Never attach a cloud audience, an unreviewed relationship or model context.
        result.localContext = false; result.audience = nil; result.sensitivity = .device
        try result.validate()
        return result
    }
}

package struct AgentMissionPlan: Equatable, Sendable {
    package var steps: [AgentMissionStep]
    package var projectTitle: String?
    package init(steps: [AgentMissionStep] = [], projectTitle: String? = nil) {
        self.steps = steps; self.projectTitle = projectTitle
    }
}

package enum AgentMissionDraft {
    package static let maximum = AgentMissionModelContract.maximum

    package static func suspect(_ value: String) -> Bool { AgentMissionModelContract.suspect(value) }

    /// Literal commands separated by newlines, semicolons or explicit sequence
    /// connectors. An ambiguous whole request is never partially executed.
    package static func literal(_ goal: String, now: Date = .now) throws -> [AgentMissionStep] {
        try literalPlan(goal, now: now).steps
    }

    package static func literalPlan(_ goal: String, now: Date = .now) throws -> AgentMissionPlan {
        guard goal.count <= 1200, !suspect(goal) else { throw AgentMissionIssue.secret }
        let unified = goal.replacingOccurrences(of: #"(?i)\s*[,;]?\s*(?:а\s+)?(?:и\s+)?(?:затем|потом)\s+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+и\s+(?=(?:добавь|создай|запиши|запланируй|сохрани)\s+(?:мне\s+)?(?:задачу|заметку|событие|проект)\b)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: ";", with: "\n")
        let clauses = unified.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clauses.isEmpty, clauses.count <= maximum + 1 else { throw AgentMissionIssue.limit }
        var steps: [AgentMissionStep] = []
        var projectTitle: String?
        for clause in clauses {
            if let draft = SimpleTaskCommand.draft(clause, now: now) {
                var step = AgentMissionStep(title: draft.text)
                if let due = draft.due {
                    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.timeZone = Intent.zone; formatter.dateFormat = "yyyy-MM-dd HH:mm"
                    step.deadline = formatter.string(from: due)
                }
                steps.append(step)
            } else if let value = Intent.capture(#"^(?:создай|добавь)\s+(?:новый\s+)?проект\s*[: ]+(.+)$"#, clause)?.first {
                guard projectTitle == nil, validProjectTitle(value) else { throw AgentMissionIssue.ambiguous }
                projectTitle = value
            } else if let value = Intent.capture(#"^(?:сохрани|запиши|добавь)\s+заметку\s*[: ]+(.+)$"#, clause)?.first,
                      !value.isEmpty {
                steps.append(.init(title: value, destination: .note))
            } else if let value = Intent.capture(#"^(?:добавь|запланируй|создай)\s+событие\s*[: ]+(.+)$"#, clause)?.first,
                      !value.isEmpty {
                var form = ThoughtInboxForm(.init(text: value, capturedAt: now))
                form.choose(.event)
                var step = AgentMissionStep(title: value, destination: .event)
                step.start = form.start; step.duration = form.duration
                steps.append(step)
            } else { throw AgentMissionIssue.ambiguous }
        }
        guard steps.count <= maximum else { throw AgentMissionIssue.limit }
        return .init(steps: steps, projectTitle: projectTitle)
    }

    package static func validProjectTitle(_ value: String) -> Bool {
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return (2...80).contains(q.count) && q == value && !q.contains(where: \.isNewline) &&
            !suspect(q) && !q.hasPrefix("/") && !q.contains("?") &&
            Intent.capture(#"\b(?:если|представь|допустим|отмени|удали|отправь|переименуй|перенеси)\b|\bи\s+(?:добавь|создай|запиши|запланируй|сохрани|задачи|задачу)\b|\bс\s+задачами\b"#, q) == nil
    }

    package static func explicitlyRequestsProject(_ goal: String) -> Bool {
        Intent.capture(#"\b(?:создай|создать|добавь|заведи|организуй)\s+(?:новый\s+|мне\s+)?проект\b"#, goal) != nil
    }

    // Only a bounded JSON array of task title strings. No model deadline,
    // command name, credential, tool argument or hidden action is accepted.
    package static func generated(_ raw: String) throws -> [AgentMissionStep] {
        guard raw.utf8.count <= 8_192,
              let titles = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
              (1...maximum).contains(titles.count) else { throw AgentMissionIssue.malformed }
        var seen = Set<String>()
        return try titles.map { rawTitle in
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...180).contains(title.count), title.utf8.count <= 1440,
                  !title.contains(where: \.isNewline), !suspect(title),
                  !title.unicodeScalars.contains(where: { $0.value < 32 }),
                  !title.hasPrefix("/"), seen.insert(title.normalized).inserted else { throw AgentMissionIssue.malformed }
            return .init(title: title, fromModel: true)
        }
    }

    private static func toolObjects(_ raw: String) -> [[String: String]]? {
        let bytes = Array(raw.utf8)
        var i = 0
        func skip() { while i < bytes.count && [9, 10, 13, 32].contains(bytes[i]) { i += 1 } }
        skip(); guard i < bytes.count, bytes[i] == 91 else { return nil }; i += 1
        var result: [[String: String]] = []
        while true {
            skip(); guard i < bytes.count, bytes[i] == 123 else { return nil }
            let start = i
            i += 1
            var quoted = false
            while i < bytes.count {
                if quoted && bytes[i] == 92 { i += 2; continue }
                if bytes[i] == 34 { quoted.toggle() }
                else if !quoted && bytes[i] == 125 { break }
                else if !quoted && (bytes[i] == 123 || bytes[i] == 91 || bytes[i] == 93) { return nil }
                i += 1
            }
            guard i < bytes.count, !quoted, bytes[i] == 125 else { return nil }
            i += 1
            guard let item = ActionResolver.strictObject(String(decoding: bytes[start..<i], as: UTF8.self)) else { return nil }
            result.append(item)
            guard result.count <= maximum + 1 else { return nil }
            skip(); guard i < bytes.count else { return nil }
            if bytes[i] == 93 { i += 1; skip(); return i == bytes.count ? result : nil }
            guard bytes[i] == 44 else { return nil }; i += 1
        }
    }

    /// Model tool selection is limited to creating local task drafts and at
    /// most one project draft. No IDs, timings, deletion or external calls.
    package static func generatedPlan(_ raw: String) throws -> AgentMissionPlan {
        guard raw.utf8.count <= 8_192 else { throw AgentMissionIssue.malformed }
        if let items = try? generated(raw) { return .init(steps: items) }
        guard let array = toolObjects(raw),
              (1...maximum + 1).contains(array.count) else { throw AgentMissionIssue.malformed }
        var titles: [String] = []
        var project: String?
        for value in array {
            guard Set(value.keys) == ["tool", "title"], let tool = value["tool"], let title = value["title"] else {
                throw AgentMissionIssue.malformed
            }
            switch tool {
            case "create_task": titles.append(title)
            case "create_project":
                guard project == nil, validProjectTitle(title) else { throw AgentMissionIssue.malformed }
                project = title
            default: throw AgentMissionIssue.malformed
            }
        }
        guard titles.count <= maximum, !titles.isEmpty || project != nil else { throw AgentMissionIssue.malformed }
        let steps = titles.isEmpty ? [] : try generated(String(decoding: JSONEncoder().encode(titles), as: UTF8.self))
        return .init(steps: steps, projectTitle: project)
    }

}

package struct AgentProjectTarget: Equatable, Sendable {
    package let id: UUID
    package let revision: Int
    package init(id: UUID, revision: Int) { self.id = id; self.revision = revision }
}
