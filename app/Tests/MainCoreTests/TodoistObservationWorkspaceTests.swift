import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor TodoistObservationOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}

@MainActor struct TodoistObservationWorkspaceTests {
    private let binding = String(repeating: "a", count: 64)
    private let otherBinding = String(repeating: "b", count: 64)
    private func cache(fetched: Date, due: Date, count: Int = 25) -> ObservationCache {
        .todoist(.init(tasks: (1...count).map {
            .init(id: "fixture-id-\($0)", title: "fixture-private-task-\($0)", due: "fixture-date",
                  deadline: nil, recurring: false, overdue: false, priority: 4, dueAt: due, deadlineAt: nil)
        }, fetched: fetched))
    }
    @Test func exactReadScopeLimitedRowsAndSeparateObservationGrant() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent("main-todoist-observe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = ProfileKeys(), server = TodoistObservationOffline(), now = Date()
        let space = try Workspace(directory: dir, keys: keys, server: server)
        let due = now.addingTimeInterval(1000), first = cache(fetched: now, due: due)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshObservationCache(first, binding: binding, confidential: false, now: now)
        }
        try space.setAgentServiceReadGrant(.todoist, grant: AgentServiceStoredGrant(source: .todoist, binding: binding))
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshObservationCache(first, binding: binding, confidential: false, now: now)
        }
        try await space.enableObservationCache(.todoist, binding: binding, confidential: false)
        let processed = try await space.refreshObservationCache(first, binding: binding, confidential: false, now: now)
        #expect(processed.accepted == 20)
        let page = try await space.observationCachePage(.todoist, binding: binding, cache: first, confidential: false, now: now)
        #expect(page.partial && page.pending.count == 20)
        #expect(page.attention.groups.contains { $0.reasons.contains(.deadlineNear) })
        let json = String(decoding: try JSONEncoder().encode(page.entries.map(\.event)), as: UTF8.self)
        #expect(!json.contains("fixture-"))
        try await space.acknowledgeObservationCache(Set(page.pending.map { $0.event.id }), page: page, binding: binding,
                                                    cache: first, confidential: false, now: now)
        let reopened = try Workspace(directory: dir, keys: keys, server: server)
        let later = now.addingTimeInterval(60), same = cache(fetched: later, due: due)
        let repeatRead = try await reopened.refreshObservationCache(same, binding: binding, confidential: false, now: later)
        #expect(repeatRead.duplicates == 20 && repeatRead.pending == 0)
        let afterDue = now.addingTimeInterval(1001), overdue = cache(fetched: afterDue, due: due)
        let newlyDue = try await reopened.refreshObservationCache(overdue, binding: binding, confidential: false, now: afterDue)
        #expect(newlyDue.accepted == 20 && newlyDue.pending == 20)
        try reopened.setAgentServiceReadGrant(.todoist, grant: AgentServiceStoredGrant(source: .todoist, binding: otherBinding))
        await #expect(throws: ObservationIssue.denied) {
            _ = try await reopened.observationCachePage(.todoist, binding: binding, cache: overdue, confidential: false, now: afterDue)
        }
        let different = try await reopened.observationCachePage(.todoist, binding: otherBinding, cache: overdue, confidential: false, now: afterDue)
        #expect(different.status.health == .disabled && different.entries.isEmpty)
        try await reopened.disableObservationCache(.todoist, confidential: false)
        #expect(await server.count() == 0)
    }
}
