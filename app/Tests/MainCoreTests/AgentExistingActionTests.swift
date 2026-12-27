import Foundation
import MainDomain
import Testing
@testable import MainCore

struct AgentExistingActionTests {
    private let owner = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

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
    private func row(_ draft: Draft, owner: UUID? = nil, revision: Int = 1) throws -> Record {
        let at = now.addingTimeInterval(-60)
        let fixture = FixtureRecord(owner: owner ?? self.owner, created: at, updated: at, revision: revision,
                                    history: [.init(number: revision, saved: at, data: draft)])
        return try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(fixture))
    }
    private func task(_ title: String, done: Bool = false, device: Bool = true) -> Draft {
        var d = Draft(title, kind: .task)
        d.sensitivity = device ? .device : .ordinary; d.done = done
        d.observed = now.addingTimeInterval(-120); d.category = .projects
        return d
    }
    private func resolve(_ action: AgentExistingAction, rows: [Record], projects: [ProjectItem] = [],
                         grants: Grants = Grants(), blocked: Set<UUID> = []) -> AgentExistingAction.Resolution {
        action.resolve(tasks: rows, projects: projects, owner: owner, grants: grants, blockedIDs: blocked, now: now)
    }

    @Test func exactTitleNeverFuzzyAndAmbiguousRequiresExactSelection() throws {
        let a = try row(task("Сделать эскиз"))
        let b = try row(task("Сделать эскиз", done: true))
        let c = try row(task("Сделать эскиз обложки"))
        let action = AgentExistingAction.completeTask(title: "сделать  эскиз")
        let results = resolve(action, rows: [a,b,c])
        #expect(results.match == .ambiguous)
        #expect(Set(results.candidates.map(\.id)) == Set([a.id,b.id]))
        #expect(results.candidates.first(where: { $0.id == b.id })?.status == .alreadyDone)
        let selected = try #require(results.candidates.first(where: { $0.id == a.id }))
        #expect(try results.selected(selected.selection).id == a.id)
        #expect(throws: AgentExistingAction.Issue.selection) {
            _ = try results.selected(.init(id: c.id, revision: c.revision, target: .task))
        }
        #expect(throws: AgentExistingAction.Issue.selection) {
            _ = try results.selected(.init(id: a.id, revision: a.revision + 1, target: .task))
        }
        #expect(resolve(.completeTask(title: "эскиз"), rows: [a,b,c]).match == .missing)
        #expect(resolve(.completeTask(title: "Сделай эскиз"), rows: [a,b,c]).match == .missing)
    }

    @Test func scopeStatusAndWholeFieldOnlyEdit() throws {
        var draft = task("Проверить образец")
        draft.priority = .high
        draft.due = now.addingTimeInterval(3600)
        draft.booking = Booking(35)
        let source = try row(draft)
        let ordinary = try row(task("Проверить образец", device: false))
        let action = AgentExistingAction.renameTask(title: "Проверить образец", newTitle: "Проверить новый образец")
        let candidates = resolve(action, rows: [source,ordinary])
        #expect(candidates.match == .ambiguous && candidates.candidates.first(where: { $0.id == ordinary.id })?.status == .notDevice)
        let selected = try #require(candidates.candidates.first(where: { $0.id == source.id }))
        let mutation = try action.taskMutation(source, selected: selected.selection)
        var expected = draft; expected.text = "Проверить новый образец"
        #expect(mutation.data == expected && mutation.expected == source.revision && mutation.origin == .editor)
        let done = AgentExistingAction.completeTask(title: draft.text)
        let completed = try done.taskMutation(source, selected: selected.selection)
        var expectedDone = draft; expectedDone.done = true
        #expect(completed.data == expectedDone)
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try action.taskMutation(ordinary, selected: .init(id: ordinary.id, revision: ordinary.revision, target: .task))
        }
        let blocked = resolve(action, rows: [source], blocked: [source.id])
        #expect(blocked.candidates.first?.status == .blocked)
        var grants = Grants(); grants.blockedWrites = [.projects]
        #expect(resolve(action, rows: [source], grants: grants).candidates.first?.status == .blocked)
        grants.blockedContext = [.projects]
        #expect(resolve(action, rows: [source], grants: grants).candidates.isEmpty)
        #expect(resolve(action, rows: [source], grants: Grants(tasks: false)).match == .unavailable)
        let otherOwner = try row(draft, owner: UUID())
        #expect(resolve(action, rows: [source,otherOwner]).match == .unavailable)
        #expect(resolve(action, rows: [source,source]).match == .unavailable)
    }

    @Test func onlyOneProjectStepAndNoDuplicateOrCompletedProject() throws {
        var board = ProjectBoard()
        let id = try board.create(title: "Керамика", goal: "Проверить материалы", now: now.addingTimeInterval(-120))
        let project = try #require(board.projects.first)
        let action = AgentExistingAction.addProjectStep(projectTitle: "керамика", stepTitle: "Эскиз")
        let resolution = resolve(action, rows: [], projects: board.projects)
        #expect(resolution.match == .single)
        let candidate = try #require(resolution.candidates.first)
        let edit = try action.projectEdit(project, selected: candidate.selection)
        try board.change(id, revision: project.revision, edit: edit, now: now.addingTimeInterval(-60))
        let changed = try #require(board.projects.first)
        #expect(changed.revision == project.revision + 1 && changed.goal == project.goal && changed.steps.count == 1)
        #expect(changed.steps[0].title == "Эскиз" && !changed.steps[0].done)
        #expect(resolve(action, rows: [], projects: board.projects).candidates.first?.status == .duplicateStep)
        #expect(throws: AgentExistingAction.Issue.stale) { _ = try action.projectEdit(changed, selected: candidate.selection) }
        try board.change(id, revision: changed.revision, edit: .status(.completed), now: now)
        let next = AgentExistingAction.addProjectStep(projectTitle: "Керамика", stepTitle: "Материалы")
        #expect(resolve(next, rows: [], projects: board.projects).candidates.first?.status == .completedProject)
    }

    @Test func projectCompletionUsesExactStepAndChangesOnlyDone() throws {
        var board = ProjectBoard()
        let id = try board.create(title: "Керамика", goal: "Проверить материалы", now: now.addingTimeInterval(-120))
        for title in ["Эскиз", "Эскиз обложки", "Обжиг"] {
            let previous = try #require(board.projects.first)
            try board.change(id, revision: previous.revision, edit: .addStep(title), now: now.addingTimeInterval(-60))
        }
        let prior = try #require(board.projects.first)
        let action = AgentExistingAction.completeProjectStep(projectTitle: "керамика", stepTitle: "эскиз")
        let selected = try #require(resolve(action, rows: [], projects: board.projects).candidates.first)
        #expect(selected.status == .selectable)
        let edit = try action.projectEdit(prior, selected: selected.selection)
        try board.change(id, revision: prior.revision, edit: edit, now: now)
        let next = try #require(board.projects.first)
        var expected = prior.steps
        expected[0].done = true
        #expect(next.steps == expected && next.status == prior.status && next.goal == prior.goal)
        #expect(resolve(action, rows: [], projects: board.projects).candidates.first?.status == .alreadyDone)
        #expect(resolve(.completeProjectStep(projectTitle: "Керамика", stepTitle: "обложки"), rows: [], projects: board.projects).candidates.first?.status == .missingStep)
        #expect(throws: AgentExistingAction.Issue.stale) { _ = try action.projectEdit(next, selected: selected.selection) }
        var grants = Grants(); grants.blockedWrites = [.projects]
        #expect(resolve(.completeProjectStep(projectTitle: "Керамика", stepTitle: "Обжиг"), rows: [], projects: board.projects, grants: grants).candidates.first?.status == .blocked)
    }

    @Test func idsSecretsCommandsAndNoChangesDoNotCreateMutations() throws {
        let source = try row(task("Эскиз"))
        let invalid: [AgentExistingAction] = [
            .completeTask(title: source.id.uuidString),
            .completeTask(title: "#001"), .completeTask(title: "/задачи"),
            .renameTask(title: "Эскиз", newTitle: "password: synthetic"),
            .renameTask(title: "Эскиз", newTitle: "sudo rm -rf /"),
            .addProjectStep(projectTitle: "Керамика", stepTitle: "Строка\nещё")
        ]
        for action in invalid {
            #expect(!action.valid)
            #expect(resolve(action, rows: [source]).match == .invalid)
        }
        let same = AgentExistingAction.renameTask(title: "Эскиз", newTitle: "эскиз")
        #expect(resolve(same, rows: [source]).candidates.first?.status == .noChange)
        #expect(throws: AgentExistingAction.Issue.duplicate) {
            _ = try same.taskMutation(source, selected: .init(id: source.id, revision: source.revision, target: .task))
        }
    }
    @Test func priorityEditsOnlyOneExistingOpenDeviceTask() throws {
        var draft = task("Проверить синтетический образец")
        draft.due = now.addingTimeInterval(3600)
        draft.booking = Booking(35)
        let source = try row(draft)
        let action = AgentExistingAction.setTaskPriority(title: draft.text, priority: .high)
        let result = resolve(action, rows: [source])
        let target = try #require(result.candidates.first)
        #expect(target.status == .selectable)
        var expected = draft
        expected.priority = .high
        #expect(try action.taskMutation(source, selected: target.selection).data == expected)
        let same = try row(expected)
        #expect(resolve(action, rows: [same]).candidates.first?.status == .noChange)
        let closed = try row(task(draft.text, done: true))
        #expect(resolve(action, rows: [closed]).candidates.first?.status == .alreadyDone)
        #expect(resolve(action, rows: [source], blocked: [source.id]).candidates.first?.status == .blocked)
    }

    @Test func absoluteDeadlineOnlyChangesDateAndRejectsPastOrFixedBooking() throws {
        let deadline = try #require(AgentTaskDeadline(literal: "21.01.2030 18:30"))
        #expect(deadline.date.timeIntervalSince1970 > now.timeIntervalSince1970)
        #expect(AgentTaskDeadline(literal: "31.02.2030 18:30") == nil)
        #expect(AgentTaskDeadline(literal: "21.01.2030 25:30") == nil)
        var draft = task("Проверить срок")
        draft.priority = .high
        let source = try row(draft)
        let action = AgentExistingAction.setTaskDeadline(title: draft.text, deadline: deadline)
        let target = try #require(resolve(action, rows: [source]).candidates.first)
        #expect(target.status == .selectable)
        draft.due = deadline.date
        #expect(try action.taskMutation(source, selected: target.selection, now: now).data == draft)
        let past = try #require(AgentTaskDeadline(literal: "01.01.2020 18:30"))
        #expect(resolve(.setTaskDeadline(title: draft.text, deadline: past), rows: [source]).candidates.first?.status == .blocked)
        #expect(throws: AgentExistingAction.Issue.blocked) {
            _ = try action.taskMutation(source, selected: target.selection, now: deadline.date)
        }
    }

}
