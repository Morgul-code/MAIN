import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct AgentMissionWorkspaceTests {
    @Test func oneReviewedBatchCreatesAndLinksTheWholePlanPersistently() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let projectID = try ws.createProject(title: "Synthetic mission project", goal: "Fixture", confidential: false)
        let project = try #require(ws.projects(confidential: false).first)
        let steps = [AgentMissionStep(title: "Синтетическая первая задача", fromModel: true),
                     AgentMissionStep(title: "Синтетическая вторая задача", fromModel: true),
                     AgentMissionStep(title: "Синтетическая заметка", destination: .note)]
        let review = try ws.prepareAgentBatch(steps, project: .init(id: projectID, revision: project.revision), confidential: false)
        #expect(ws.records.isEmpty && ws.projects(confidential: false).first?.recordIDs.isEmpty == true)
        let receipts = try ws.confirmAgentBatch(review, confidential: false)
        #expect(receipts.count == 3 && receipts.allSatisfy { $0.delivery == .device })
        #expect(ws.records.count == 3 && ws.queue.isEmpty && ws.cursor == 0)
        #expect(ws.records.allSatisfy { $0.current?.sensitivity == .device && $0.current?.audience == nil && $0.current?.localContext == false })
        let linked = try #require(ws.projects(confidential: false).first)
        #expect(Set(linked.recordIDs) == Set(receipts.map(\.target)))
        #expect(throws: DomainError.conflict) { _ = try ws.confirmAgentBatch(review, confidential: false) }
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.records == ws.records && reopened.projects(confidential: false).first?.recordIDs == linked.recordIDs)
        #expect(reopened.queue.isEmpty)
    }

    @Test func collisionAndDuplicateNeverPartiallyCommit() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let good = AgentMissionStep(title: "Синтетическое дело")
        #expect(throws: DomainError.duplicate) {
            _ = try ws.prepareAgentBatch([good, .init(title: good.title)], project: nil, confidential: false)
        }
        #expect(ws.records.isEmpty)
        var first = AgentMissionStep(title: "Синтетическая встреча 1", destination: .event)
        first.start = "завтра в 12:00"; first.duration = "45"
        var second = AgentMissionStep(title: "Синтетическая встреча 2", destination: .event)
        second.start = "завтра в 12:15"; second.duration = "45"
        #expect(throws: DomainError.collision) { _ = try ws.prepareAgentBatch([good, first, second], project: nil, confidential: false) }
        #expect(ws.records.isEmpty && ws.queue.isEmpty)
    }

    @Test func reviewIsOneUseAndBoundToScopeGrantsTimeAndProjectRevision() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let now = Date()
        let rows = [AgentMissionStep(title: "Синтетическая задача")]
        let expired = try ws.prepareAgentBatch(rows, project: nil, confidential: false, now: now)
        #expect(throws: DomainError.expired) { _ = try ws.confirmAgentBatch(expired, confidential: false, now: now.addingTimeInterval(121)) }
        let canceled = try ws.prepareAgentBatch(rows, project: nil, confidential: false, now: now)
        ws.cancelAgentBatch(canceled)
        #expect(throws: DomainError.conflict) { _ = try ws.confirmAgentBatch(canceled, confidential: false, now: now) }
        let revoked = try ws.prepareAgentBatch(rows, project: nil, confidential: false, now: now)
        var grants = ws.grants; grants.tasks = false; try ws.allow(grants)
        #expect(throws: DomainError.conflict) { _ = try ws.confirmAgentBatch(revoked, confidential: false, now: now) }
        #expect(ws.records.isEmpty)
        grants.tasks = true; try ws.allow(grants)
        let id = try ws.createProject(title: "Synthetic revision", goal: "", confidential: false, now: now)
        let project = try #require(ws.projects(confidential: false).first)
        let scoped = try ws.prepareAgentBatch(rows, project: .init(id: id, revision: project.revision), confidential: false, now: now)
        try ws.editProject(id, revision: project.revision, edit: .details("Synthetic renamed", ""), chat: Dialogue(LocalProvider()), confidential: false, now: now)
        #expect(throws: DomainError.conflict) { _ = try ws.confirmAgentBatch(scoped, confidential: false, now: now) }
        #expect(ws.records.isEmpty && ws.projects(confidential: false).first?.recordIDs.isEmpty == true)
    }
    @Test func localPlanningContextOnlyContainsExplicitlyAllowedTasksAndGoals() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        var permitted = Draft("Синтетическое разрешённое дело", kind: .task)
        permitted.category = .education; permitted.sensitivity = .device; permitted.localContext = true
        var denied = Draft("Синтетическое скрытое дело", kind: .task)
        denied.sensitivity = .device; denied.localContext = false
        var financial = Draft("Синтетический финансовый план", kind: .goal)
        financial.category = .finance; financial.sensitivity = .device; financial.localContext = true
        for draft in [permitted, denied, financial] {
            let approval = try ws.propose(.init(draft.isTask ? .createTask : .remember, data: draft))
            _ = try await ws.confirm(approval)
        }
        let context = ws.agentLocalContext(confidential: false)
        #expect(context.items.count == 1 && context.lines.first?.contains(permitted.text) == true)
        #expect(!context.lines.joined().contains(denied.text) && !context.lines.joined().contains(financial.text))
        #expect(ws.agentLocalContext(confidential: true).items.isEmpty)
        var grants = ws.grants; grants.blockedContext.insert(.education); try ws.allow(grants)
        #expect(!ws.isAgentLocalContextCurrent(context, confidential: false))
        #expect(ws.agentLocalContext(confidential: false).items.isEmpty)
    }

    @Test func agentChatProjectGrantAndReadProjectionAreBoundToProfileAndRevision() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let id = try ws.createProject(title: "Synthetic project title", goal: "Hidden project details", confidential: false)
        #expect(throws: DomainError.forbidden) { _ = try ws.agentChatRead(.projects, confidential: false) }
        try ws.setAgentLoopProjectRead(true)
        let snapshot = try ws.agentChatRead(.projects, confidential: false)
        #expect(snapshot.lines.joined().contains("Synthetic project title"))
        #expect(!snapshot.lines.joined().contains("Hidden project details"))
        #expect(ws.isAgentChatReadCurrent(snapshot, confidential: false))
        let project = try #require(ws.projects(confidential: false).first)
        try ws.editProject(id, revision: project.revision, edit: .details("Renamed", "Other details"), chat: Dialogue(LocalProvider()), confidential: false)
        #expect(!ws.isAgentChatReadCurrent(snapshot, confidential: false))
        try ws.setAgentLoopProjectRead(false)
        #expect(throws: DomainError.forbidden) { _ = try ws.agentChatRead(.projects, confidential: false) }
    }

    @Test func scopedProjectReadShowsOnlyOneProjectAndNoStoredTextOrOtherProject() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let id = try ws.createProject(title: "Fixture Alpha", goal: "Hidden alpha goal", confidential: false)
        _ = try ws.createProject(title: "Fixture Beta", goal: "Hidden beta goal", confidential: false)
        let project = try #require(ws.projects(confidential: false).first(where: { $0.id == id }))
        try ws.editProject(id, revision: project.revision, edit: .addStep("Fixture first step"), chat: Dialogue(LocalProvider()), confidential: false)
        #expect(throws: DomainError.forbidden) { _ = try ws.agentChatRead(.project("Fixture Alpha"), confidential: false) }
        try ws.setAgentLoopProjectRead(true)
        let scoped = try ws.agentChatRead(.project("fixture alpha"), confidential: false)
        let text = scoped.lines.joined(separator: " ")
        #expect(scoped.eligibleCount == 1)
        #expect(text.contains("Fixture Alpha") && text.contains("Fixture first step"))
        #expect(!text.contains("Fixture Beta") && !text.contains("Hidden alpha goal"))
        #expect(try ws.agentChatRead(.project("Fixture"), confidential: false).eligibleCount == 0)
        #expect(ws.isAgentChatReadCurrent(scoped, confidential: false))
        #expect(throws: DomainError.forbidden) { _ = try ws.agentChatRead(.project("Fixture Alpha"), confidential: true) }
        let current = try #require(ws.projects(confidential: false).first(where: { $0.id == id }))
        try ws.editProject(id, revision: current.revision, edit: .addFile(try ProjectTextCopy(name: "README.md", text: "Synthetic body")), chat: Dialogue(LocalProvider()), confidential: false)
        let selection = try #require(AgentProjectReadIntent.file("Покажи файл «README.md» проекта «Fixture Alpha»"))
        let file = try ws.agentChatRead(.projectFile(selection), confidential: false)
        #expect(file.lines.joined().contains("Synthetic body"))
        #expect(ws.isAgentChatReadCurrent(file, confidential: false))
        try ws.setAgentLoopProjectRead(false)
        #expect(!ws.isAgentChatReadCurrent(scoped, confidential: false))
        #expect(!ws.isAgentChatReadCurrent(file, confidential: false))
    }

    @Test func standingOptInCreatesProjectAndTasksTogetherWithoutAllowingOtherOperations() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let request = AgentMissionRequest(goal: "Создай проект Синтетический проект с задачами", executeRequested: true)
        let rows = [AgentMissionStep(title: "Синтетическое действие", fromModel: true)]
        let review = try ws.prepareAgentBatch(rows, project: nil, newProjectTitle: "Синтетический проект", confidential: false)
        #expect(!ws.agentAutoLocalCreation && ws.records.isEmpty && ws.projects(confidential: false).isEmpty)
        #expect(throws: DomainError.forbidden) { _ = try ws.confirmAutomaticAgentMission(review, request: request, confidential: false) }
        try ws.setAgentPreferences(autoCreate: true, localContext: false)
        let current = try ws.prepareAgentBatch(rows, project: nil, newProjectTitle: "Синтетический проект", confidential: false)
        let result = try ws.confirmAutomaticAgentMission(current, request: request, confidential: false)
        #expect(result.projectCreated && result.receipts.count == 1)
        let projectID = try #require(result.projectID)
        #expect(ws.projects(confidential: false).first?.id == projectID && ws.projects(confidential: false).first?.recordIDs == result.receipts.map(\.target))
        let note = try ws.prepareAgentBatch([.init(title: "Синтетическая заметка", destination: .note)], project: nil, confidential: false)
        #expect(throws: DomainError.forbidden) { _ = try ws.confirmAutomaticAgentMission(note, request: request, confidential: false) }
        #expect(ws.records.count == 1)
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.agentAutoLocalCreation && reopened.projects(confidential: false).first?.id == projectID)
    }

}
