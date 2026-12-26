import Foundation
import MainDomain
import Testing
@testable import MainCore

struct MorningBriefingTests {
    private let owner = UUID()
    private let day = Schedule.day(Date(timeIntervalSince1970: 1_800_000_000))
    private func at(_ h: Int, _ m: Int = 0) -> Date { day.addingTimeInterval(Double(h * 60 + m) * 60) }

    private struct FixtureVersion: Encodable {
        let number: Int
        let saved: Date
        let origin = Origin.editor
        let data: Draft
    }
    private struct FixtureRecord: Encodable {
        let id = UUID()
        let owner: UUID
        let created: Date
        let updated: Date
        let revision: Int
        let cursor = 1
        let history: [FixtureVersion]
    }
    private func row(_ versions: [(Draft, Date)], owner: UUID? = nil) throws -> Record {
        let history = versions.enumerated().map { FixtureVersion(number: $0.offset + 1, saved: $0.element.1, data: $0.element.0) }
        let payload = FixtureRecord(owner: owner ?? self.owner, created: versions[0].1,
                                    updated: versions.last!.1, revision: versions.count, history: history)
        return try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(payload))
    }
    private func task(_ title: String, due: Date? = nil, start: Date? = nil,
                      duration: Int? = nil, type: BlockType = .flexible) -> Draft {
        var d = Draft(title, kind: .task)
        d.due = due
        d.booking = duration.map { Booking($0, start: start, type: type) }
        d.observed = at(7)
        return d
    }
    private func brief(_ records: [Record], now: Date? = nil, previous: Date? = nil,
                       tasks: Bool = true, memory: Bool = true, device: Bool = false) -> MorningBriefing {
        .make(records, taskDataAvailable: tasks, memoryDataAvailable: memory, deviceOnly: device,
              previous: previous, now: now ?? at(10))
    }

    @Test func localAgendaDeadlinesAndFocusRespectRealSchedule() throws {
        var urgent = task("Обложка", due: at(9))
        urgent.priority = .high
        var meeting = task("Мастерская", start: at(12), duration: 60, type: .fixed)
        meeting.booking?.travel = 20; meeting.booking?.returnTravel = 30
        var next = task("Письмо", due: at(25))
        next.priority = .high
        var course = Draft.entry(.course, title: "Синтетический предмет")
        course.course?.deadline = at(48); course.observed = at(7)
        var closed = Draft.entry(.job, title: "Закрыта")
        closed.vacancy?.stage = .closed; closed.vacancy?.deadline = at(8); closed.observed = at(7)
        var distant = task("Далёкий срок", due: at(24 * 7))
        distant.priority = .normal
        let records = try [urgent, meeting, next, course, closed, distant].map { try row([($0, at(7))]) }
        let result = brief(records)
        #expect(result.available && result.openTodayCount == 2 && result.overdueCount == 1)
        #expect(result.noDurationCount == 1)
        #expect(result.meetings.map(\.title) == ["Мастерская"])
        #expect(result.deadlines.map(\.title) == ["Обложка", "Письмо", "Синтетический предмет"])
        #expect(result.focusCandidates.map(\.title) == ["Обложка", "Письмо"])
        #expect(result.focusCandidates.last?.detail.contains("Высокий приоритет") == true)
        #expect(result.windows.map { ($0.start == at(10) && $0.end == at(11,40)) || ($0.start == at(13,45) && $0.end == at(21)) } == [true,true])
        #expect(result.windows.map(\.minutes) == [100,435])
        #expect(result.changes.isEmpty && result.since == nil)
    }

    @Test func overlappingBlocksReturningTripAndMinuteRounding() throws {
        var first = task("Первая", start: at(10,30), duration: 40, type: .fixed)
        first.booking?.travel = 15
        let second = task("Вторая", start: at(11,15), duration: 45, type: .fixed)
        var completed = task("Дорога", start: at(9), duration: 60, type: .fixed)
        completed.booking?.returnTravel = 15
        let prior = completed; completed.done = true
        let rows = try [row([(first,at(7))]), row([(second,at(7))]),
                        row([(prior,at(7)),(completed,at(10))])]
        let result = brief(rows, now: at(10).addingTimeInterval(31))
        // Completed block still occupies up to 10:30; overlap with travel
        // for first and second joins everything through 12:15.
        #expect(result.windows.map(\.start) == [at(12,15)])
        #expect(result.windows.map(\.end) == [at(21)])
        #expect(result.completedTodayCount == 1)
        let empty = brief([], now: at(10).addingTimeInterval(31))
        #expect(empty.windows.first?.start == at(10,1))
        #expect(brief([],now:at(21)).windows.isEmpty)
    }

    @Test func checkpointDistinguishesChangesFromExpiredWindows() throws {
        let old = task("Старое")
        let updated = task("Обновлённое")
        let added = task("Добавлено")
        let passed = task("Истёкшее", due: at(9))
        let window = task("Время прошло", start: at(8), duration: 45, type: .fixed)
        var done = task("Завершено")
        let notDone = done; done.done = true
        var reopened = task("Возвращено")
        let initial = reopened
        var wasDone = reopened; wasDone.done = true
        reopened.priority = .high
        let records = try [
            row([(old,at(6))]), row([(old,at(6)),(updated,at(8,15))]),
            row([(added,at(9,30))]), row([(passed,at(6))]), row([(window,at(6))]),
            row([(notDone,at(6)),(done,at(9,45)),(done,at(9,50))]),
            row([(initial,at(6)),(wasDone,at(7)),(reopened,at(9,20))])
        ]
        let result = brief(records, previous: at(8))
        let reasons = Dictionary(uniqueKeysWithValues: result.changes.map { ($0.entry.title,$0.reasons) })
        #expect(reasons["Старое"] == nil)
        #expect(reasons["Обновлённое"] == [.updated])
        #expect(reasons["Добавлено"] == [.created])
        #expect(reasons["Истёкшее"] == [.deadlinePassed])
        #expect(reasons["Время прошло"] == [.windowPassed])
        #expect(reasons["Завершено"] == [.completed])
        #expect(reasons["Возвращено"] == [.updated])
        #expect(result.completedTodayCount == 1)
        #expect(brief(records, previous: at(11)).changes.isEmpty)
    }

    @Test func privacyAndAmbiguousSnapshotsFailClosed() throws {
        var privateTask = task("На устройстве", due: at(9))
        privateTask.sensitivity = .device
        let ordinary = task("НЕ ПОКАЗЫВАТЬ", due: at(9))
        let first = try row([(privateTask,at(8))])
        let second = try row([(ordinary,at(8))])
        let device = brief([first,second], previous: at(7), device: true)
        #expect(device.deadlines.map(\.title) == ["На устройстве"])
        #expect(device.changes.map(\.entry.title) == ["На устройстве"])
        let disabled = brief([first,second], tasks: false, memory: false)
        #expect(!disabled.available && disabled.deadlines.isEmpty && disabled.windows.isEmpty)
        let duplicate = brief([first,first])
        #expect(!duplicate.available && duplicate.changes.isEmpty)
        let other = try row([(ordinary,at(8))], owner: UUID())
        #expect(!brief([first,other]).available)
    }

    @Test func moduleAlertsUseRecordedRiskAndDoNotRepeatSupersededRecovery() throws {
        var course = Draft.entry(.course, title: "Синтетический предмет")
        course.course?.parts = [GradePart("Экзамен", "4", "100")]
        course.course?.threshold = "6"; course.course?.rounding = .whole
        course.observed = at(7)
        var vacancy = Draft.entry(.job, title: "Подготовка")
        vacancy.vacancy?.stage = .interview; vacancy.observed = at(7)
        var workout = Draft.entry(.workout, title: "Сложная нагрузка")
        workout.training?.recovery = 2; workout.observed = at(7)
        var newer = Draft.entry(.workout, title: "Новый отчёт")
        newer.training?.recovery = 8; newer.observed = at(9)
        let rows = try [course,vacancy,workout].map { try row([($0,at(8))]) }
        #expect(Set(brief(rows).moduleSignals.map(\.title)) == Set(["Синтетический предмет", "Подготовка", "Сложная нагрузка"]))
        let latest = try row([(newer, at(9))])
        #expect(Set(brief(rows + [latest]).moduleSignals.map(\.title)) == Set(["Синтетический предмет", "Подготовка"]))
    }

    @Test func checkpointIsCodableAndBoundToExactGrants() throws {
        let original = MorningBriefing.Checkpoint(viewedAt: at(8), grants: Grants())
        let restored = try JSONDecoder().decode(MorningBriefing.Checkpoint.self, from: JSONEncoder().encode(original))
        #expect(restored.date(for: Grants(), now: at(10)) == at(8))
        #expect(restored.date(for: Grants(tasks: false), now: at(10)) == nil)
        #expect(restored.date(for: Grants(), now: at(7)) == nil)
        var restricted = Grants(); restricted.blockedContext = [.career]
        #expect(restored.date(for: restricted, now: at(10)) == nil)
    }
}
