import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor ObservationNoNetwork: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}

@MainActor struct LocalObservationWorkspaceTests {
    @Test func previousPageCannotAcknowledgeAfterDisabledAndReenabled() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-observation-stale-ack-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let space = try Workspace(directory: path, keys: ProfileKeys(), server: ObservationNoNetwork())
        let now = Date()
        var task = Draft("Synthetic task", kind: .task)
        task.sensitivity = .device
        let approval = try space.propose(Mutation(.createTask, data: task), now: now)
        _ = try await space.confirm(approval, now: now)
        try await space.enableLocalObservation(confidential: false)
        _ = try await space.refreshLocalObservation(confidential: false, now: now)
        let before = try await space.localObservationPage(confidential: false, now: now)
        let id = try #require(before.pending.first?.event.id)
        try await space.disableLocalObservation(confidential: false)
        try await space.enableLocalObservation(confidential: false)
        _ = try await space.refreshLocalObservation(confidential: false, now: now)
        let after = try await space.localObservationPage(confidential: false, now: now)
        #expect(after.pending.first?.event.id == id)
        await #expect(throws: ObservationIssue.staleGrant) {
            try await space.acknowledgeLocalObservation([id], page: before, confidential: false)
        }
        let retained = try await space.localObservationPage(confidential: false, now: now)
        #expect(retained.pending.first?.event.id == id)
        try await space.acknowledgeLocalObservation([id], page: after, confidential: false)
        let reviewed = try await space.localObservationPage(confidential: false, now: now)
        #expect(reviewed.pending.isEmpty)
    }

    @Test func acknowledgedTaskReappearsWhenItsDeadlineBandChangesWithoutRevision() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-observation-deadline-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let space = try Workspace(directory: path, keys: ProfileKeys(), server: ObservationNoNetwork())
        let now = Date()
        var task = Draft("Synthetic deadline", kind: .task)
        task.sensitivity = .device; task.due = now.addingTimeInterval(90_000)
        let approval = try space.propose(Mutation(.createTask, data: task), now: now)
        _ = try await space.confirm(approval, now: now)
        try await space.enableLocalObservation(confidential: false)
        _ = try await space.refreshLocalObservation(confidential: false, now: now)
        let initial = try await space.localObservationPage(confidential: false, now: now)
        let first = try #require(initial.pending.first?.event.id)
        try await space.acknowledgeLocalObservation([first], page: initial, confidential: false)
        let near = now.addingTimeInterval(4000)
        let receipt = try await space.refreshLocalObservation(confidential: false, now: near)
        #expect(receipt.accepted == 1 && receipt.pending == 1)
        let soon = try await space.localObservationPage(confidential: false, now: near)
        let second = try #require(soon.pending.first?.event.id)
        #expect(second != first && soon.attention.groups.first?.reasons.contains(.deadlineNear) == true)
        try await space.acknowledgeLocalObservation([second], page: soon, confidential: false)
        let overdue = now.addingTimeInterval(90_001)
        _ = try await space.refreshLocalObservation(confidential: false, now: overdue)
        let late = try await space.localObservationPage(confidential: false, now: overdue)
        let third = try #require(late.pending.first?.event.id)
        #expect(third != second && third != first && late.attention.groups.first?.reasons.contains(.overdue) == true)
    }

    @Test func explicitLocalSnapshotRestartAndPermissionBoundary() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent("main-local-observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = ProfileKeys(), server = ObservationNoNetwork(), now = Date()
        let space = try Workspace(directory: dir, keys: keys, server: server)
        var draft = Draft("Synthetic fixture only", kind: .task)
        draft.sensitivity = .device; draft.due = now.addingTimeInterval(-60)
        let approval = try space.propose(Mutation(.createTask, data: draft), now: now)
        _ = try await space.confirm(approval, now: now)
        let disabled = try await space.localObservationPage(confidential: false, now: now)
        #expect(disabled.status.health == .disabled && disabled.entries.isEmpty)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshLocalObservation(confidential: false, now: now)
        }
        try await space.enableLocalObservation(confidential: false)
        let empty = try await space.localObservationPage(confidential: false, now: now)
        #expect(empty.status.health == .idle && empty.entries.isEmpty)
        let refresh = try await space.refreshLocalObservation(confidential: false, now: now)
        #expect(refresh.accepted == 1 && refresh.pending == 1)
        let page = try await space.localObservationPage(confidential: false, now: now)
        let first = try #require(page.pending.first)
        #expect(first.event.id != approval.operation.target && first.event.subject != approval.operation.target)
        #expect(page.attention.groups.first?.reasons.contains(.overdue) == true)
        try await space.acknowledgeLocalObservation([first.event.id], page: page, confidential: false)
        let reopened = try Workspace(directory: dir, keys: keys, server: server)
        let restarted = try await reopened.localObservationPage(confidential: false, now: now)
        #expect(restarted.entries.first?.event.id == first.event.id && restarted.pending.isEmpty)
        let repeatRead = try await reopened.refreshLocalObservation(confidential: false, now: now)
        #expect(repeatRead.duplicates == 1 && repeatRead.pending == 0)
        var grants = Grants(); grants.tasks = false
        try reopened.allow(grants)
        #expect(!reopened.localObservationCurrent(restarted, confidential: false))
        let revoked = try await reopened.localObservationPage(confidential: false, now: now)
        #expect(revoked.entries.isEmpty && revoked.attention.groups.isEmpty)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await reopened.refreshLocalObservation(confidential: false, now: now)
        }
        try await reopened.disableLocalObservation(confidential: false)
        let disabledAgain = try await reopened.localObservationPage(confidential: false, now: now)
        #expect(disabledAgain.entries.isEmpty && disabledAgain.status.health == .disabled)
        #expect(await server.count() == 0)
    }
    @Test func staleWorkspaceCannotDisplayOrRefreshAfterOtherInstanceRevokesPermission() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-observation-stale-profile-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let keys = ProfileKeys(), server = ObservationNoNetwork()
        let first = try Workspace(directory: path, keys: keys, server: server)
        let now = Date()
        var task = Draft("Synthetic task", kind: .task)
        task.sensitivity = .device
        let approval = try first.propose(Mutation(.createTask, data: task), now: now)
        _ = try await first.confirm(approval, now: now)
        try await first.enableLocalObservation(confidential: false)
        _ = try await first.refreshLocalObservation(confidential: false, now: now)
        let before = try await first.localObservationPage(confidential: false, now: now)
        #expect(!before.entries.isEmpty)
        let other = try Workspace(directory: path, keys: keys, server: server)
        var grants = Grants()
        grants.tasks = false
        try other.allow(grants)
        #expect(!first.localObservationCurrent(before, confidential: false))
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await first.localObservationPage(confidential: false, now: now)
        }
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await first.refreshLocalObservation(confidential: false, now: now)
        }
        let current = try await other.localObservationPage(confidential: false, now: now)
        #expect(current.entries.isEmpty)
        #expect(await server.count() == 0)
    }
}
