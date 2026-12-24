import Foundation

package enum WorkFormat: String, Codable, CaseIterable, Sendable {
    case unknown = "Не указан", remote = "Удалённо", hybrid = "Гибрид", office = "В офисе"
}
package enum Stage: String, Codable, CaseIterable, Sendable {
    case saved = "Сохранена", preparing = "Подготовка", applied = "Отклик отправлен вручную"
    case interview = "Собеседование", offer = "Оффер", closed = "Закрыта"
}
package struct Vacancy: Codable, Equatable, Sendable {
    package var stack = ""
    package var level = ""
    package var format = WorkFormat.unknown
    package var priority = Priority.normal
    package var stage = Stage.saved
    package var url = ""
    package var checked: Date?
    package var deadline: Date?
    package var letter = ""
    package init() {}
    package var skills: [String] {
        stack.split(whereSeparator: { ",;/".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
    func validate() throws {
        guard stack.count <= 240, level.count <= 80, letter.count <= 1600, url.count <= 400,
              [checked, deadline].compactMap({ $0 }).allSatisfy({ (0...7258118400).contains($0.timeIntervalSince1970) })
        else { throw DomainError.invalid }
        if !url.isEmpty {
            guard let ref = URLComponents(string: url), ref.scheme == "https",
                  ref.host?.isEmpty == false, ref.user == nil, ref.password == nil, ref.fragment == nil,
                  ref.query == nil else { throw DomainError.invalid }
        }
    }
    package func matches(stack filter: String, level selected: String, format choice: WorkFormat?, stage current: Stage?) -> Bool {
        let terms = filter.normalized.split(whereSeparator: { " ,;".contains($0) })
        return terms.allSatisfy { stack.normalized.contains($0) } &&
            (selected.isEmpty || level.normalized.contains(selected.normalized)) &&
            (choice == nil || choice == format) && (current == nil || current == stage)
    }
}

package struct Training: Codable, Equatable, Sendable {
    package var minutes: Int?
    package var techniques = ""
    package var positions = ""
    package var success = ""
    package var difficulty = ""
    package var load: Int?
    package var recovery: Int?
    package var next = ""
    package init() {}
    func validate() throws {
        let notes = [techniques, positions, success, difficulty, next]
        guard notes.allSatisfy({ $0.count <= 320 && $0.utf8.count <= 1280 }),
              minutes.map({ (1...720).contains($0) }) ?? true,
              [load, recovery].compactMap({ $0 }).allSatisfy({ (1...10).contains($0) }),
              minutes != nil || load != nil || recovery != nil || notes.contains(where: { !$0.normalized.isEmpty })
        else { throw DomainError.invalid }
    }
    package var focus: String {
        if !next.isEmpty { return next }
        if !difficulty.isEmpty { return "Обсудить с тренером · " + difficulty }
        if !techniques.isEmpty { return "Согласовать с тренером повторение · " + techniques }
        return "Уточнить цель с тренером"
    }
}

extension Kind {
    package var structured: Bool { [.rules, .course, .job, .workout].contains(self) }
    package var requiredCategory: MemoryCategory? {
        switch self {
        case .rules: .routine
        case .course: .education
        case .job: .career
        case .workout: .sport
        default: nil
        }
    }
}
extension Draft {
    package static func entry(_ kind: Kind, title: String = "") -> Draft {
        var d = Draft(title, kind: kind)
        if let category = kind.requiredCategory { d.category = category }
        switch kind {
        case .course: d.course = Course()
        case .job: d.vacancy = Vacancy()
        case .workout:
            d.training = Training()
            d.sensitivity = .sensitive
            d.localContext = false
        case .rules:
            d.rules = DayRules()
            d.localContext = false
        default: break
        }
        return d
    }
    func validateActivity() throws {
        guard (kind == .course) == (course != nil), (kind == .job) == (vacancy != nil),
              (kind == .workout) == (training != nil) else { throw DomainError.invalid }
        guard kind.structured else { return }
        guard category == kind.requiredCategory, text.count <= 180, !text.contains("\n"),
              derivedFrom.isEmpty, confidence == .reported, review == nil, topic.isEmpty else { throw DomainError.invalid }
        try course?.validate()
        try vacancy?.validate()
        try training?.validate()
        if training != nil && (audience != nil || sensitivity == .ordinary) { throw DomainError.forbidden }
    }
}
