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
}
