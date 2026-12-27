import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

private actor DirectTaskOfflineServer: ServerConnection {
    nonisolated let networked: Bool
    private var calls = 0
    init(networked: Bool = false) { self.networked = networked }
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response {
        calls += 1
        throw DomainError.unavailable
    }
    func count() -> Int { calls }
}

@MainActor struct DirectTaskCompletionTests {
    private func create(_ title: String, in space: Workspace, due: Date? = nil,
                        booking: Booking? = nil) async throws -> Record {
        var data = Draft(title, kind: .task)
        data.sensitivity = .device
        data.category = .projects
        data.due = due
        data.booking = booking
        let review = try space.propose(Mutation(.createTask, data: data))
        _ = try await space.confirm(review)
        return try #require(space.record(review.operation.target))
    }

    private func taskList(_ main: Client, space: Workspace) {
        main.workspace = space
        main.openLibrary(.tasks)
        main.panel.search = "Синтет"
        main.panel.category = .projects
        main.panel.filterPrivate = .device
        main.panel.taskScope = .today
    }

    @Test func checkboxCompletesAndReopensWithoutReviewOrNavigationAndPersists() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-direct-task-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = DirectTaskOfflineServer(), main = Client()
        let space = try Workspace(directory: root, keys: keys, server: server)
        let first = try await create("Синтетическая задача", in: space, due: Date().addingTimeInterval(-3600))
        let unrelated = try await create("Синтетическая другая задача", in: space)
        taskList(main, space: space)

        #expect(await main.requestVisibleTaskCompletion(first, in: space))
        let done = try #require(space.record(first.id))
        var expected = try #require(first.current)
        expected.done = true
        #expect(done.current == expected && done.revision == first.revision + 1)
        #expect(space.receipt?.target == first.id && space.receipt?.revision == done.revision)
        #expect(space.receipt?.delivery == .device && space.receipt?.verb == .editTask)
        let committed = try #require(space.receipt?.operation)
        #expect(space.journal.filter { $0.operation == committed && $0.result == .committed }.count == 1)
        #expect(space.record(unrelated.id) == unrelated)
        #expect(space.approval == nil && !main.confirming && space.queue.isEmpty)
        #expect(main.libraryOpen && main.panel.section == .tasks && main.panel.current == nil && !main.panel.editing)
        #expect(main.panel.taskScope == .today && main.panel.search == "Синтет")
        #expect(main.panel.category == .projects && main.panel.filterPrivate == .device)
        #expect(main.panel.message == "Задача выполнена.")
        #expect(!space.taskTriage().items.contains(where: { $0.id == first.id }))
        #expect(space.records.filter { $0.current?.done == true }.map(\.id) == [first.id])

        // Repeated click on the original rendered row cannot toggle it back.
        #expect(!(await main.requestVisibleTaskCompletion(first, in: space)))
        #expect(space.record(first.id) == done)
        #expect(space.journal.filter { $0.operation == committed && $0.result == .committed }.count == 1)

        let reopened = try Workspace(directory: root, keys: keys, server: server)
        #expect(reopened.record(first.id) == done)
        main.workspace = reopened
        main.panel.taskScope = .completed
        #expect(await main.requestVisibleTaskCompletion(done, in: reopened))
        #expect(reopened.record(first.id)?.current?.done == false)
        #expect(reopened.record(first.id)?.revision == done.revision + 1)
        #expect(main.panel.taskScope == .completed && main.panel.current == nil && main.libraryOpen)
        #expect(main.panel.search == "Синтет" && main.panel.message == "Задача возвращена в работу.")
        #expect(await server.count() == 0)
    }

    @Test func staleScopeRevokedLockedPendingAndRemoteFailClosed() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-direct-denied-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = Client(), server = DirectTaskOfflineServer(), keys = ProfileKeys()
        let space = try Workspace(directory: root.appendingPathComponent("owner"), keys: keys, server: server)
        let row = try await create("Синтетический образец", in: space)
        taskList(main, space: space)
        main.busy = true
        #expect(!(await main.requestVisibleTaskCompletion(row, in: space)))
        main.busy = false
        let approval = try space.propose(Mutation(.remember, data: Draft("Синтетическая заметка")))
        #expect(!(await main.requestVisibleTaskCompletion(row, in: space)))
        #expect(space.approval == approval)
        try space.cancel()
        try space.allow(Grants(tasks: false))
        #expect(!(await main.requestVisibleTaskCompletion(row, in: space)))
        try space.allow(Grants())
        var restricted = Grants()
        restricted.blockedWrites = [.projects]
        try space.allow(restricted)
        #expect(!(await main.requestVisibleTaskCompletion(row, in: space)))
        try space.allow(Grants())
        await #expect(throws: DomainError.forbidden) {
            try await space.changeTaskCompletionFromOwnerClick(row, scope: UUID(), confidential: false)
        }
        let foreign = try Workspace(directory: root.appendingPathComponent("another"), keys: ProfileKeys(), server: server)
        main.workspace = foreign
        #expect(!(await main.requestVisibleTaskCompletion(row, in: space)))
        main.workspace = space
        #expect(space.record(row.id) == row && space.approval == nil && space.queue.isEmpty)

        let remoteServer = DirectTaskOfflineServer(networked: true)
        let remote = try Workspace(directory: root.appendingPathComponent("remote"), keys: ProfileKeys(), server: remoteServer)
        let remoteRow = try await create("Синтетический удалённый образец", in: remote)
        taskList(main, space: remote)
        #expect(!(await main.changeVisibleTaskCompletion(remoteRow, in: remote)))
        #expect(remote.record(remoteRow.id) == remoteRow && remote.approval == nil)
        #expect(main.panel.current == nil && main.panel.taskScope == .today)
        #expect(!(await main.requestVisibleTaskCompletion(remoteRow, in: remote)))
        #expect(remote.record(remoteRow.id) == remoteRow)
        #expect(remote.approval?.operation.target == remoteRow.id)
        #expect(remote.approval?.operation.expected == remoteRow.revision)
        #expect(remote.approval?.operation.data?.done == true)
        try remote.cancel()
        #expect(remote.record(remoteRow.id) == remoteRow)
        #expect(await server.count() == 0)
        #expect(await remoteServer.count() == 0)
    }

    @Test func staleReplicaAndBlockedDependencyDoNotCommitOrNavigate() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-direct-replica-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = DirectTaskOfflineServer(), main = Client()
        let space = try Workspace(directory: root, keys: keys, server: server)
        let prior = try await create("Синтетический первый шаг", in: space)
        var booking = Booking(35); booking.after = prior.id
        let blocked = try await create("Синтетический второй шаг", in: space, booking: booking)
        taskList(main, space: space)
        #expect(!(await main.requestVisibleTaskCompletion(blocked, in: space)))
        #expect(space.record(blocked.id) == blocked)
        let fresh = try Workspace(directory: root, keys: keys, server: server)
        try fresh.allow(Grants(tasks: false))
        #expect(!(await main.requestVisibleTaskCompletion(prior, in: space)))
        #expect(space.record(prior.id) == prior && space.approval == nil)
        #expect(main.panel.current == nil && main.panel.taskScope == .today)
        let restored = try Workspace(directory: root, keys: keys, server: server)
        #expect(restored.record(prior.id) == prior && !restored.grants.tasks)
        #expect(await server.count() == 0)
    }
}
