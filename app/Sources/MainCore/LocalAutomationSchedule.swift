import Foundation
import MainDomain

package enum LocalAutomationKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case dailyBrief, deadlines, freeWindows, goals
    package var id: String { rawValue }
    package var title: String {
        switch self {
        case .dailyBrief: "Сводка дня"
        case .deadlines: "Проверка дедлайнов"
        case .freeWindows: "Окна в плане"
        case .goals: "Готовность к целям"
        }
    }
    package var detail: String {
        switch self {
        case .dailyBrief: "Открытые дела, просроченные задачи и ближайший сохранённый блок."
        case .deadlines: "Просрочка, сроки следующих семи календарных дней, учебные риски."
        case .freeWindows: "Незанятые отрезки в доступном плане с дорогой и перерывами."
        case .goals: "Цели, которым нужен пересмотр, и статус подтверждённых шагов."
        }
    }
    package var defaultMinute: Int {
        switch self {
        case .dailyBrief: 8 * 60
        case .deadlines: 12 * 60
        case .freeWindows: 9 * 60
        case .goals: 18 * 60
        }
    }
}

package enum LocalAutomationCadence: String, Codable, CaseIterable, Hashable, Sendable {
    case daily, weekdays, weekly
    package var label: String {
        switch self {
        case .daily: "Каждый день"
        case .weekdays: "Будни"
        case .weekly: "Раз в неделю"
        }
    }
}

package struct LocalAutomationSettings: Codable, Equatable, Sendable {
    package var enabled: Bool
    package var minute: Int
    package var cadence: LocalAutomationCadence
    // Gregorian weekday: 1 = Sunday, 2 = Monday ... 7 = Saturday.
    package var weekday: Int

    package init(enabled: Bool, minute: Int, cadence: LocalAutomationCadence = .daily, weekday: Int = 2) {
        self.enabled = enabled
        self.minute = minute
        self.cadence = cadence
        self.weekday = weekday
    }

    var valid: Bool { (0..<1440).contains(minute) && (1...7).contains(weekday) }

    package var timeText: String { String(format: "%02d:%02d МСК", minute / 60, minute % 60) }
}

package enum LocalAutomationStatus: String, Codable, Equatable, Sendable {
    case completed = "Выполнена"
    case unavailable = "Нет подтверждённых данных"
    case permissionDenied = "Нет разрешения на чтение"
}

/// Only aggregate results, no task titles, private notes, model payloads,
/// account identifiers, or external credentials. Bound to the read grants.
package struct LocalAutomationResult: Codable, Equatable, Sendable {
    package let status: LocalAutomationStatus
    let report: String?
    let readGrants: Grants?

    static func complete(_ report: String, grants: Grants) -> Self {
        .init(status: .completed, report: report, readGrants: grants)
    }
    static let denied = Self(status: .permissionDenied, report: nil, readGrants: nil)
    static let unavailable = Self(status: .unavailable, report: nil, readGrants: nil)

    var valid: Bool {
        switch status {
        case .completed:
            guard let report, let readGrants else { return false }
            return !report.isEmpty && report.count <= 2000 && report.utf8.count <= 8000 &&
                readGrants.memory && readGrants.tasks
        default:
            return report == nil && readGrants == nil
        }
    }

    package func visibleText(grants: Grants, confidential: Bool) -> String {
        guard status == .completed else { return status.rawValue + ". Ничего не изменено." }
        guard !confidential, grants.tasks, grants.memory, readGrants == grants else {
            return "Права доступа изменились. Прежняя сводка скрыта."
        }
        return report ?? "Результат недоступен."
    }
}

package struct LocalAutomationRun: Codable, Equatable, Sendable {
    package let slot: Date
    package let performed: Date
    package let result: LocalAutomationResult

    var valid: Bool {
        LocalAutomationSchedule.validDate(slot) && LocalAutomationSchedule.validDate(performed) && performed >= slot && result.valid
    }
}

package struct LocalAutomationRule: Codable, Equatable, Identifiable, Sendable {
    package let kind: LocalAutomationKind
    package private(set) var settings: LocalAutomationSettings
    // Enabling or changing the schedule starts future slots only.
    private(set) var enabledAt: Date?
    package private(set) var last: LocalAutomationRun?
    package var id: String { kind.id }

    init(kind: LocalAutomationKind) {
        self.kind = kind
        settings = .init(enabled: false, minute: kind.defaultMinute,
                         cadence: kind == .goals ? .weekly : .daily)
    }
    var valid: Bool {
        settings.valid && settings.enabled == (enabledAt != nil) &&
            (enabledAt.map(LocalAutomationSchedule.validDate) ?? true) &&
            (last.map(\.valid) ?? true)
    }

    mutating func configure(_ value: LocalAutomationSettings, now: Date) throws {
        guard value.valid, LocalAutomationSchedule.validDate(now) else { throw DomainError.invalid }
        guard settings != value else { return }
        settings = value
        enabledAt = value.enabled ? now : nil
    }

    /// The calendar is explicitly MAIN's Moscow timezone, not the host
    /// timezone. A non-existent wall-clock slot is skipped; a repeated time
    /// chooses the first occurrence, once for that calendar day.
    func candidate(on date: Date, calendar: Calendar) -> Date? {
        guard valid, settings.enabled, let enabledAt else { return nil }
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day)
        switch settings.cadence {
        case .daily: break
        case .weekdays: guard (2...6).contains(weekday) else { return nil }
        case .weekly: guard weekday == settings.weekday else { return nil }
        }
        let wall = DateComponents(hour: settings.minute / 60, minute: settings.minute % 60, second: 0)
        guard let slot = calendar.nextDate(after: day.addingTimeInterval(-1), matching: wall,
                                           matchingPolicy: .strict, repeatedTimePolicy: .first, direction: .forward),
              calendar.isDate(slot, inSameDayAs: day), slot >= enabledAt,
              last.map({ slot > $0.slot }) ?? true else { return nil }
        return slot
    }

    /// On sleep/restart process only the current day's missed slot. Never
    /// replay an old day or retroactively run after enabling a new schedule.
    func due(now: Date, calendar: Calendar = Schedule.calendar) -> Date? {
        guard LocalAutomationSchedule.validDate(now), let slot = candidate(on: now, calendar: calendar),
              slot <= now else { return nil }
        return slot
    }

    package func next(now: Date = Date(), calendar: Calendar = Schedule.calendar) -> Date? {
        guard LocalAutomationSchedule.validDate(now), valid, settings.enabled else { return nil }
        let today = calendar.startOfDay(for: now)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            if let slot = candidate(on: day, calendar: calendar) { return slot }
        }
        return nil
    }

    mutating func record(_ result: LocalAutomationResult, slot: Date, now: Date,
                         calendar: Calendar = Schedule.calendar) throws {
        guard result.valid, due(now: now, calendar: calendar) == slot else { throw DomainError.invalid }
        last = LocalAutomationRun(slot: slot, performed: now, result: result)
    }
}

/// One bounded rule per preset. Stored only inside the encrypted Workspace
/// replica, with the run record and scheduling watermark in the same commit.
/// No due-slot history replay and no external side effects.
struct LocalAutomationSchedule: Codable, Equatable, Sendable {
    private let version = 1
    private(set) var rules = LocalAutomationKind.allCases.map(LocalAutomationRule.init(kind:))

    // Kept explicitly for decoding; a corrupted or unknown schema must not run.
    private enum CodingKeys: String, CodingKey { case version, rules }
    init() {}
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .version) == 1 else { throw DomainError.damaged }
        rules = try c.decode([LocalAutomationRule].self, forKey: .rules)
        guard valid else { throw DomainError.damaged }
    }

    var valid: Bool {
        rules.count == LocalAutomationKind.allCases.count &&
            Set(rules.map(\.kind)) == Set(LocalAutomationKind.allCases) && rules.allSatisfy(\.valid)
    }
    static func validDate(_ date: Date) -> Bool { (0...7258118400).contains(date.timeIntervalSince1970) }

    mutating func configure(_ kind: LocalAutomationKind, _ settings: LocalAutomationSettings, now: Date) throws {
        guard valid, let index = rules.firstIndex(where: { $0.kind == kind }) else { throw DomainError.damaged }
        try rules[index].configure(settings, now: now)
    }

    func due(now: Date, calendar: Calendar = Schedule.calendar) -> [(LocalAutomationKind, Date)] {
        guard valid else { return [] }
        return rules.compactMap { rule in rule.due(now: now, calendar: calendar).map { (rule.kind, $0) } }
    }

    mutating func record(_ kind: LocalAutomationKind, result: LocalAutomationResult, slot: Date, now: Date,
                         calendar: Calendar = Schedule.calendar) throws {
        guard valid, let index = rules.firstIndex(where: { $0.kind == kind }) else { throw DomainError.damaged }
        try rules[index].record(result, slot: slot, now: now, calendar: calendar)
    }
}
