import Foundation
import MainDomain

/// The model can name a whole existing title, not a local record UUID,
/// fuzzy selector, arbitrary edit, deletion, external target or hidden action.
package enum AgentExistingAction: Hashable, Sendable {
    case completeTask(title: String)
    case renameTask(title: String, newTitle: String)
    case setTaskPriority(title: String, priority: AgentTaskPriority)
    case setTaskDeadline(title: String, deadline: AgentTaskDeadline)
    case addProjectStep(projectTitle: String, stepTitle: String)
    case completeProjectStep(projectTitle: String, stepTitle: String)

    package enum Target: String, Hashable, Sendable { case task, project }
    package enum Issue: String, Error, LocalizedError, Sendable {
        case invalid = "Укажи точное полное название и допустимое новое значение."
        case unavailable = "Не удалось безопасно выбрать доступную локальную запись."
        case selection = "Выбери конкретную запись из результатов поиска."
        case stale = "Запись, профиль, права или поручение изменились. Повтори проверку."
        case expired = "Подтверждение устарело. Открой новую проверку."
        case blocked = "Изменение затрагивает связанные или недоступные записи. Измени их вручную."
        case duplicate = "Такая задача, запись или шаг уже есть."
        package var errorDescription: String? { rawValue }
    }

    package var target: Target {
        switch self { case .completeTask, .renameTask, .setTaskPriority, .setTaskDeadline: .task; case .addProjectStep, .completeProjectStep: .project }
    }
    package var title: String {
        switch self {
        case .completeTask(let title), .renameTask(let title, _), .setTaskPriority(let title, _), .setTaskDeadline(let title, _), .addProjectStep(let title, _), .completeProjectStep(let title, _): title
        }
    }
    package var newValue: String? {
        switch self {
        case .completeTask: nil
        case .setTaskPriority(_, let priority): priority.rawValue
        case .setTaskDeadline(_, let deadline): deadline.rawValue
        case .renameTask(_, let value), .addProjectStep(_, let value), .completeProjectStep(_, let value): value
        }
    }
    package var label: String {
        switch self {
        case .completeTask: "Завершить задачу"
        case .renameTask: "Переименовать задачу"
        case .setTaskPriority: "Изменить приоритет задачи"
        case .setTaskDeadline: "Изменить срок задачи"
        case .addProjectStep: "Добавить шаг проекта"
        case .completeProjectStep: "Завершить шаг проекта"
        }
    }

    private static func safeTitle(_ text: String, limit: Int) -> Bool {
        guard (2...limit).contains(text.count), text.utf8.count <= limit * 8,
              text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.hasPrefix("/"), !text.hasPrefix("#"), !text.contains("://"),
              !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) ||
                  (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
              }), !AgentMissionModelContract.suspect(text),
              text.range(of: #"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#,
                          options: .regularExpression) == nil,
              text.range(of: #"(?i)(?:\bsudo\b|\brm\s+-rf\b|\bcurl\s+|\bwget\s+|\bssh\s+|\bchmod\s+|\bosascript\b|\b(?:sh|bash|zsh)\s+-c\b|\x60|\$\(|\|\||&&)"#,
                          options: .regularExpression) == nil
        else { return false }
        return true
    }

    package static func domainPriority(_ value: AgentTaskPriority) -> Priority {
        switch value { case .low: .low; case .normal: .normal; case .high: .high }
    }

    package var valid: Bool {
        Self.safeTitle(title, limit: target == .project ? 80 : 180) &&
            (newValue.map { Self.safeTitle($0, limit: 180) } ?? true)
    }

    /// Whole-title comparison only. Normalization handles case, whitespace
    /// and ё/e consistently with the local task engine.
    package func matches(_ name: String) -> Bool {
        valid && title.normalized == name.normalized
    }

    package struct Selection: Hashable, Sendable {
        package let id: UUID
        package let revision: Int
        package let target: Target
        package init(id: UUID, revision: Int, target: Target) {
            self.id = id; self.revision = revision; self.target = target
        }
    }

    package enum CandidateStatus: Equatable, Sendable {
        case selectable, notDevice, alreadyDone, noChange, blocked, duplicateStep, completedProject, missingStep, ambiguousStep
        package var explanation: String? {
            switch self {
            case .selectable: nil
            case .notDevice: "Эта запись не хранится только на Mac. Используй обычный редактор задачи."
            case .alreadyDone: "Уже отмечено выполненным."
            case .noChange: "Новое название совпадает с текущим."
            case .blocked: "Изменение недоступно: права, очередь или связанные записи."
            case .duplicateStep: "Такой шаг уже существует."
            case .completedProject: "Проект завершён; его статус нужно изменить вручную."
            case .missingStep: "В проекте нет шага с таким полным названием."
            case .ambiguousStep: "Есть несколько совпадающих шагов; выбери нужный в редакторе проекта."
            }
        }
    }

    /// Local UI only. These IDs/revisions are never accepted from a model.
    package struct Candidate: Identifiable, Equatable, Sendable {
        package let selection: Selection
        package let title: String
        package let status: CandidateStatus
        package let detail: String
        package let updated: Date
        package var id: UUID { selection.id }
        package var revision: Int { selection.revision }
    }

    package enum Match: Equatable, Sendable { case single, ambiguous, missing, unavailable, invalid }
    package struct Resolution: Equatable, Sendable {
        package let action: AgentExistingAction
        package let match: Match
        package let candidates: [Candidate]
        package var explanation: String {
            switch match {
            case .single: "Найдена одна запись с точным названием. Перед изменением проверь её."
            case .ambiguous: "Есть несколько записей с таким названием. Выбери нужную вручную."
            case .missing: "Среди доступных записей точного совпадения нет."
            case .unavailable: "Не удалось безопасно выбрать доступную локальную запись."
            case .invalid: "Недопустимое название или новое значение."
            }
        }

        package func selected(_ value: Selection) throws -> Candidate {
            guard match == .single || match == .ambiguous,
                  let row = candidates.first(where: { $0.selection == value }),
                  row.status == .selectable else { throw Issue.selection }
            return row
        }
    }

    package func unavailable() -> Resolution {
        .init(action: self, match: .unavailable, candidates: [])
    }

    /// Input tasks are the current read-authorized, confirmed Workspace
    /// projection; ordinary tasks appear for disambiguation only. The host
    /// privately checks hidden collisions and linked or queued targets.
    package func resolve(tasks: [Record], projects: [ProjectItem], owner: UUID,
                         grants: Grants, blockedIDs: Set<UUID> = [], now: Date = Date()) -> Resolution {
        guard valid else { return .init(action: self, match: .invalid, candidates: []) }
        guard grants.tasks, tasks.allSatisfy({ $0.owner == owner }),
              Set(tasks.map(\.id)).count == tasks.count,
              Set(projects.map(\.id)).count == projects.count else { return unavailable() }
        var candidates: [Candidate] = []
        switch self {
        case .completeTask, .renameTask, .setTaskPriority, .setTaskDeadline:
            for row in tasks {
                guard let draft = row.current, draft.isTask, matches(draft.text),
                      draft.observed <= now, row.updated <= now,
                      draft.confidence != .outdated, draft.confidence != .disputed,
                      !grants.blockedContext.contains(draft.category), (try? draft.validate()) != nil else { continue }
                let status: CandidateStatus
                if draft.sensitivity != .device { status = .notDevice }
                else if blockedIDs.contains(row.id) || grants.blockedWrites.contains(draft.category) { status = .blocked }
                else {
                    switch self {
                    case .completeTask: status = draft.done ? .alreadyDone : .selectable
                    case .renameTask(_, let renamed): status = renamed.normalized == draft.text.normalized ? .noChange : .selectable
                    case .setTaskPriority(_, let priority):
                        status = draft.done ? .alreadyDone : draft.priority == Self.domainPriority(priority) ? .noChange : .selectable
                    case .setTaskDeadline(_, let deadline):
                        if draft.done { status = .alreadyDone }
                        else if deadline.date <= now || draft.booking?.fixed == true || !(draft.booking?.end.map { $0 <= deadline.date } ?? true) { status = .blocked }
                        else { status = draft.due == deadline.date ? .noChange : .selectable }
                    default: status = .blocked
                    }
                }
                let formatter = DateFormatter(); formatter.locale = Locale(identifier: "ru_RU")
                formatter.timeZone = Schedule.calendar.timeZone; formatter.dateFormat = "dd.MM.yyyy HH:mm"
                let details = [draft.done ? "Выполнена" : "Открыта", draft.category.rawValue, "Приоритет: " + draft.priority.rawValue,
                               draft.due.map { "Срок: " + formatter.string(from: $0) + " МСК" } ?? "Без срока",
                               "Изменена: " + formatter.string(from: row.updated) + " МСК"].joined(separator: " · ")
                candidates.append(.init(selection: .init(id: row.id, revision: row.revision, target: .task),
                                        title: draft.text, status: status, detail: details, updated: row.updated))
            }
        case .addProjectStep(_, let stepTitle), .completeProjectStep(_, let stepTitle):
            guard !grants.blockedContext.contains(.projects) else { return unavailable() }
            for project in projects where matches(project.title) && project.updated <= now {
                let status: CandidateStatus
                if project.status == .completed { status = .completedProject }
                else if grants.blockedWrites.contains(.projects) || blockedIDs.contains(project.id) { status = .blocked }
                else {
                    let exact = project.steps.filter { $0.title.normalized == stepTitle.normalized }
                    switch self {
                    case .addProjectStep: status = exact.isEmpty ? .selectable : .duplicateStep
                    case .completeProjectStep:
                        if exact.isEmpty { status = .missingStep }
                        else if exact.count > 1 { status = .ambiguousStep }
                        else { status = exact[0].done ? .alreadyDone : .selectable }
                    default: status = .blocked
                    }
                }
                candidates.append(.init(selection: .init(id: project.id, revision: project.revision, target: .project),
                                        title: project.title, status: status,
                                        detail: project.status.rawValue + " · Шагов: " + String(project.steps.count),
                                        updated: project.updated))
            }
        }
        let sorted = candidates.sorted { $0.updated == $1.updated ?
            $0.id.uuidString < $1.id.uuidString : $0.updated > $1.updated }
        return .init(action: self, match: sorted.isEmpty ? .missing : sorted.count == 1 ? .single : .ambiguous,
                     candidates: sorted)
    }

    /// Copy the entire exact live task; change only the requested field.
    /// Owner-confirmed .editor is the existing PolicyEngine edit authority,
    /// not model authority. No permission/source/booking/date changes.
    package func taskMutation(_ row: Record, selected: Selection, now: Date = Date()) throws -> Mutation {
        guard valid, target == .task, selected.target == .task, row.id == selected.id,
              row.revision == selected.revision, var draft = row.current,
              draft.isTask, draft.sensitivity == .device, matches(draft.text),
              draft.audience == nil, draft.derivedFrom.isEmpty else { throw Issue.stale }
        switch self {
        case .completeTask:
            guard !draft.done else { throw Issue.duplicate }
            draft.done = true
        case .renameTask(_, let title):
            guard title.normalized != draft.text.normalized else { throw Issue.duplicate }
            draft.text = title
        case .setTaskPriority(_, let priority):
            guard !draft.done, draft.priority != Self.domainPriority(priority) else { throw Issue.duplicate }
            draft.priority = Self.domainPriority(priority)
        case .setTaskDeadline(_, let deadline):
            guard !draft.done, deadline.date > now, draft.due != deadline.date,
                  draft.booking?.fixed != true, draft.booking?.end.map({ $0 <= deadline.date }) ?? true else { throw Issue.blocked }
            draft.due = deadline.date
        default: throw Issue.invalid
        }
        try draft.validate()
        return .init(.editTask, data: draft, existing: row, origin: .editor)
    }

    package func projectEdit(_ project: ProjectItem, selected: Selection) throws -> ProjectEdit {
        guard valid, selected.target == .project, project.id == selected.id, project.revision == selected.revision,
              matches(project.title), project.status != .completed else { throw Issue.stale }
        switch self {
        case .addProjectStep(_, let title):
            guard !project.steps.contains(where: { $0.title.normalized == title.normalized }) else { throw Issue.duplicate }
            return .addStep(title)
        case .completeProjectStep(_, let title):
            let exact = project.steps.filter { $0.title.normalized == title.normalized }
            guard exact.count == 1, let step = exact.first else { throw Issue.selection }
            guard !step.done else { throw Issue.duplicate }
            return .stepDone(step.id, true)
        default: throw Issue.invalid
        }
    }
}
