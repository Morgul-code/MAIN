import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor ExistingActionOfflineServer: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response {
        calls += 1
        throw DomainError.unavailable
    }
    func count() -> Int { calls }
}

@MainActor struct AgentExistingWorkspaceTests {
    private func localTask(_ title: String, space: Workspace, at now: Date,
                           booking: Booking? = nil) async throws -> Record {
        var d = Draft(title, kind: .task)
        d.sensitivity = .device; d.category = .projects; d.observed = now; d.booking = booking
        let card = try space.propose(Mutation(.createTask, data: d), now: now)
        #expect(try await space.confirm(card, now: now) == .device)
        return try #require(space.record(card.operation.target))
    }

    private func review(_ action: AgentExistingAction, space: Workspace, request: UUID,
                        ordinal: Int = 1, now: Date) throws -> Workspace.AgentExistingReview {
        let snapshot = try space.resolveAgentExistingAction(action, requestID: request, ordinal: ordinal,
                                                           confidential: false, now: now)
        let candidate = try #require(snapshot.resolution.candidates.first)
        return try space.prepareAgentExistingAction(snapshot, selected: candidate.selection,
                                                    requestID: request, ordinal: ordinal,
                                                    confidential: false, now: now)
    }

    @Test func renameThenCompleteReallyPersistWithBoundReceiptsAndNoIPC() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-existing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = ExistingActionOfflineServer()
        let space = try Workspace(directory: root, keys: keys, server: server)
        let now = Date(), request = UUID()
        let original = try await localTask("Проверить синтетический образец", space: space, at: now, booking: Booking(35))
        let unrelated = try await localTask("Подготовить другую карточку", space: space, at: now)
        let rename = AgentExistingAction.renameTask(title: "Проверить синтетический образец", newTitle: "Проверить новый образец")
        let first = try review(rename, space: space, request: request, now: now.addingTimeInterval(1))
        #expect(space.record(original.id) == original)
        let result = try space.confirmAgentExistingAction(first, requestID: request, confidential: false, now: now.addingTimeInterval(2))
        guard case .task(let receipt) = result else { Issue.record("Expected task receipt"); return }
        #expect(receipt.target == original.id && receipt.revision == original.revision + 1 && receipt.verb == .editTask && receipt.delivery == .device)
        let renamed = try #require(space.record(original.id))
        var expected = try #require(original.current); expected.text = "Проверить новый образец"
        #expect(renamed.current == expected && renamed.history.count == original.history.count + 1)
        #expect(space.record(unrelated.id) == unrelated)
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try space.confirmAgentExistingAction(first, requestID: request, confidential: false, now: now.addingTimeInterval(3))
        }
        let second = try review(.completeTask(title: expected.text), space: space, request: request, ordinal: 2, now: now.addingTimeInterval(3))
        let done = try space.confirmAgentExistingAction(second, requestID: request, ordinal: 2, confidential: false, now: now.addingTimeInterval(4))
        guard case .task(let completed) = done else { Issue.record("Expected completion receipt"); return }
        #expect(completed.operation != receipt.operation && completed.target == receipt.target && completed.revision == receipt.revision + 1)
        expected.done = true
        let restart = try Workspace(directory: root, keys: keys, server: server)
        #expect(restart.record(original.id)?.current == expected)
        #expect(restart.record(unrelated.id) == unrelated)
        #expect(await server.count() == 0)
    }

    @Test func staleExpiredRevokedCancelledAndCrossProfileReviewsDoNotMutate() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-existing-review-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = ExistingActionOfflineServer()
        let space = try Workspace(directory: root, keys: keys, server: server)
        let now = Date(), request = UUID()
        let original = try await localTask("Синтетическая задача", space: space, at: now)
        let action = AgentExistingAction.completeTask(title: "Синтетическая задача")
        let first = try review(action, space: space, request: request, now: now.addingTimeInterval(1))
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try space.confirmAgentExistingAction(first, requestID: UUID(), confidential: false, now: now.addingTimeInterval(2))
        }
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try space.confirmAgentExistingAction(first, requestID: request, confidential: false, now: now.addingTimeInterval(2))
        }
        let expiring = try review(action, space: space, request: request, now: now.addingTimeInterval(2))
        #expect(throws: AgentExistingAction.Issue.expired) {
            _ = try space.confirmAgentExistingAction(expiring, requestID: request, confidential: false, now: now.addingTimeInterval(63))
        }
        let cancelled = try review(action, space: space, request: request, now: now.addingTimeInterval(3))
        space.cancelAgentExistingAction(cancelled)
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try space.confirmAgentExistingAction(cancelled, requestID: request, confidential: false, now: now.addingTimeInterval(4))
        }
        let revoked = try review(action, space: space, request: request, now: now.addingTimeInterval(4))
        let second = try Workspace(directory: root, keys: keys, server: server)
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try second.confirmAgentExistingAction(revoked, requestID: request, confidential: false, now: now.addingTimeInterval(5))
        }
        var grants = Grants(); grants.blockedWrites = [.projects]
        try space.allow(grants)
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try space.confirmAgentExistingAction(revoked, requestID: request, confidential: false, now: now.addingTimeInterval(5))
        }
        #expect(space.record(original.id) == original)
        #expect(await server.count() == 0)
    }

    @Test func derivedRecordsAndHiddenQueuedHomonymCannotBeDeletedOrSelected() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-existing-links-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = ExistingActionOfflineServer()
        let space = try Workspace(directory: root, keys: keys, server: server)
        let now = Date(), request = UUID()
        let source = try await localTask("Синтетический источник", space: space, at: now)
        var child = Draft("Синтетическое производное резюме", kind: .summary)
        child.sensitivity = .device; child.category = .projects; child.observed = now
        child.derivedFrom = [source.id]
        let approval = try space.propose(Mutation(.remember, data: child), now: now)
        _ = try await space.confirm(approval, now: now)
        let derived = try #require(space.record(approval.operation.target))
        let snapshot = try space.resolveAgentExistingAction(.completeTask(title: "Синтетический источник"),
            requestID: request, confidential: false, now: now.addingTimeInterval(1))
        let candidate = try #require(snapshot.resolution.candidates.first)
        #expect(candidate.status == .blocked)
        #expect(throws: AgentExistingAction.Issue.selection) {
            _ = try space.prepareAgentExistingAction(snapshot, selected: candidate.selection, requestID: request,
                                                     confidential: false, now: now.addingTimeInterval(2))
        }
        #expect(space.record(source.id) == source && space.record(derived.id) == derived)
        let local = try await localTask("Синтетический омоним", space: space, at: now)
        var ordinary = Draft("Синтетический омоним", kind: .task)
        ordinary.observed = now
        let queued = try space.propose(Mutation(.createTask, data: ordinary), now: now)
        #expect(try await space.confirm(queued, now: now) == .queued)
        let ambiguous = try space.resolveAgentExistingAction(.completeTask(title: "Синтетический омоним"),
            requestID: request, confidential: false, now: now.addingTimeInterval(3))
        #expect(ambiguous.resolution.match == .unavailable && ambiguous.resolution.candidates.isEmpty)
        #expect(space.record(local.id) == local && space.queue.count == 1)
        #expect(await server.count() == 0)
    }

    @Test func projectStepUsesActualBoardAndReturnsItsNewStableID() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-existing-project-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = ExistingActionOfflineServer()
        let space = try Workspace(directory: root, keys: keys, server: server)
        let now = Date(), request = UUID()
        let id = try space.createProject(title: "Керамика", goal: "Проверить образец", confidential: false, now: now)
        let original = try #require(space.projects(confidential: false).first)
        let action = AgentExistingAction.addProjectStep(projectTitle: "Керамика", stepTitle: "Подготовить эскиз")
        let card = try review(action, space: space, request: request, now: now.addingTimeInterval(1))
        #expect(space.projects(confidential: false).first == original)
        let result = try space.confirmAgentExistingAction(card, requestID: request, confidential: false, now: now.addingTimeInterval(2))
        guard case .projectStep(let projectID, let revision, let stepID, let title) = result else {
            Issue.record("Expected actual project step receipt"); return
        }
        #expect(projectID == id && revision == original.revision + 1 && title == "Подготовить эскиз")
        let restarted = try Workspace(directory: root, keys: keys, server: server)
        let saved = try #require(restarted.projects(confidential: false).first)
        #expect(saved.steps.first?.id == stepID && saved.steps.first?.title == title)
        #expect(saved.goal == original.goal && saved.status == original.status && saved.recordIDs == original.recordIDs)
        let duplicate = try space.resolveAgentExistingAction(action, requestID: request, confidential: false, now: now.addingTimeInterval(3))
        #expect(duplicate.resolution.candidates.first?.status == .duplicateStep)
        #expect(throws: AgentExistingAction.Issue.stale) {
            _ = try space.confirmAgentExistingAction(card, requestID: request, confidential: false, now: now.addingTimeInterval(3))
        }
        let complete = try review(.completeProjectStep(projectTitle: "Керамика", stepTitle: title),
                                  space: space, request: request, ordinal: 2, now: now.addingTimeInterval(4))
        #expect(space.projects(confidential: false).first?.steps.first?.done == false)
        let actual = try space.confirmAgentExistingAction(complete, requestID: request, ordinal: 2,
                                                           confidential: false, now: now.addingTimeInterval(5))
        guard case .projectStepCompleted(let completedProject, let completedRevision, let completedStep, let completedTitle) = actual else {
            Issue.record("Expected verified completion receipt"); return
        }
        #expect(completedProject == id && completedRevision == revision + 1 && completedStep == stepID && completedTitle == title)
        let reopened = try Workspace(directory: root, keys: keys, server: server)
        let finished = try #require(reopened.projects(confidential: false).first)
        var expected = saved.steps
        expected[0].done = true
        #expect(finished.steps == expected && finished.status == saved.status && finished.goal == saved.goal)
    }
}
