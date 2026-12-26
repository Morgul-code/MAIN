import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor BriefingOfflineServer: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response {
        calls += 1
        throw DomainError.unavailable
    }
    func count() -> Int { calls }
}

private actor BriefingSnapshotServer: ServerConnection {
    let owner: UUID
    let epoch = UUID()
    private var calls = 0

    init(owner: UUID) { self.owner = owner }
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func count() -> Int { calls }
    func call(_ route: Request.Route) async throws -> Response {
        calls += 1
        switch route {
        case .changes: return Response(snapshot: Snapshot(owner: owner), epoch: epoch)
        default: throw DomainError.unavailable
        }
    }
}

@MainActor struct MorningBriefingWorkspaceTests {
    @Test func checkpointIsEncryptedProfileScopedAndNeverCallsServer() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("main-briefing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys(), server = BriefingOfflineServer()
        let path = folder.appendingPathComponent("owner")
        let workspace = try Workspace(directory: path, keys: keys, server: server)
        let now = Date()
        var task = Draft("Проверить синтетический образец", kind: .task)
        task.sensitivity = .device
        let approval = try workspace.propose(Mutation(.createTask, data: task), now: now)
        _ = try await workspace.confirm(approval, now: now)
        let page = workspace.morningBriefing(confidential: false, now: now.addingTimeInterval(1))
        #expect(page.brief.available && page.brief.deviceOnly && page.brief.since == nil)
        try workspace.markMorningBriefingViewed(page, confidential: false, now: now.addingTimeInterval(2))
        let restarted = try Workspace(directory: path, keys: keys, server: server)
        let next = restarted.morningBriefing(confidential: false, now: now.addingTimeInterval(3))
        #expect(next.brief.since == page.brief.date)
        #expect(throws: DomainError.unavailable) {
            try restarted.markMorningBriefingViewed(page, confidential: false, now: now.addingTimeInterval(4))
        }
        let other = try Workspace(directory: folder.appendingPathComponent("other"), keys: ProfileKeys(), server: server)
        #expect(other.morningBriefing(confidential: false, now: now.addingTimeInterval(4)).brief.since == nil)
        #expect(await server.count() == 0)
        let bytes = try Data(contentsOf: path.appendingPathComponent("replica.sealed"))
        #expect(bytes.range(of: Data("morningBriefingDevice".utf8)) == nil)
        #expect(bytes.range(of: Data(task.text.utf8)) == nil)
        var grants = Grants(); grants.memory = false
        try restarted.allow(grants)
        #expect(!restarted.isMorningBriefingCurrent(next, confidential: false))
        #expect(restarted.morningBriefing(confidential: false, now: now.addingTimeInterval(4)).brief.since == nil)
    }

    @Test func offlineAndConfidentialViewsDoNotAdvanceConnectedCursor() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("main-briefing-scope-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys(), server = BriefingSnapshotServer(owner: keys.owner)
        let workspace = try Workspace(directory: folder, keys: keys, server: server)
        let now = Date()
        var task = Draft("Проверить синтетическую карточку", kind: .task); task.sensitivity = .device
        let approval = try workspace.propose(Mutation(.createTask, data: task), now: now)
        _ = try await workspace.confirm(approval, now: now)
        await workspace.sync()
        #expect(workspace.connected)
        let full = workspace.morningBriefing(confidential: false, now: now.addingTimeInterval(1))
        #expect(!full.brief.deviceOnly && full.brief.since == nil)
        try workspace.markMorningBriefingViewed(full, confidential: false, now: now.addingTimeInterval(1))
        let limited = workspace.morningBriefing(confidential: true, now: now.addingTimeInterval(2))
        #expect(limited.brief.deviceOnly && limited.brief.since == nil)
        try workspace.markMorningBriefingViewed(limited, confidential: true, now: now.addingTimeInterval(2))
        #expect(workspace.morningBriefing(confidential: false, now: now.addingTimeInterval(3)).brief.since == full.brief.date)
        let before = await server.count()
        await workspace.offline()
        let offline = workspace.morningBriefing(confidential: false, now: now.addingTimeInterval(4))
        #expect(offline.brief.deviceOnly && offline.brief.since == limited.brief.date)
        try workspace.markMorningBriefingViewed(offline, confidential: false, now: now.addingTimeInterval(4))
        #expect(await server.count() == before)
        await workspace.sync()
        #expect(workspace.morningBriefing(confidential: false, now: now.addingTimeInterval(5)).brief.since == full.brief.date)
    }
}
